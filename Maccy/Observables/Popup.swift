import AppKit.NSRunningApplication
import Defaults
import KeyboardShortcuts
import Observation

enum PopupState {
  // Default; shortcut will toggle the popup
  case toggle
  // In this mode, every additional press of the main key
  // will cycle to the next item in the paste history list.
  // Releasing the modifier keys will accept selection and close the popup
  case cycle
  // Transition state when the shortcut is first pressed and
  // we don't know whether we are in "toggle" or "cycle" mode.
  case opening
}

@Observable
class Popup {
  static let verticalSeparatorPadding = 6.0
  static let horizontalSeparatorPadding = 6.0
  static let verticalPadding: CGFloat = 5
  static let horizontalPadding: CGFloat = 5
  static let minimumPreviewHeight: CGFloat = 150

  // Radius used for items inset by the padding. Ensures they visually have the same curvature
  // as the menu.
  static let cornerRadius: CGFloat = if #available(macOS 26.0, *) {
    7
  } else {
    4
  }

  static let itemHeight: CGFloat = if #available(macOS 26.0, *) {
    24
  } else {
    22
  }

  var needsResize = false
  var height: CGFloat = 0
  var headerHeight: CGFloat = 0
  var panelChromeHeight: CGFloat = 0
  var extraTopHeight: CGFloat = 0
  var extraBottomHeight: CGFloat = 0
  var footerHeight: CGFloat = 0

  private var eventsMonitor: Any?

  private var state: PopupState = .toggle
  private var isOpening = false
  private var openingTask: Task<Void, Never>?
  private var openingID: UUID?

  init() {
    KeyboardShortcuts.onKeyDown(for: .popup, action: handleFirstKeyDown)
    initEventsMonitor()
  }

  deinit {
    deinitEventsMonitor()
  }

  func initEventsMonitor() {
    guard eventsMonitor == nil else { return }

    self.eventsMonitor = NSEvent.addLocalMonitorForEvents(
      matching: [.flagsChanged, .keyDown],
      handler: handleEvent
    )
  }

  func deinitEventsMonitor() {
    guard let eventsMonitor else { return }

    NSEvent.removeMonitor(eventsMonitor)
  }

  func open(height: CGFloat, at popupPosition: PopupPosition = Defaults[.popupPosition]) {
    guard !isOpening else { return }
    guard AppState.shared.appDelegate?.panel.isPresented != true else { return }
    isOpening = true
    MainActor.assumeIsolated {
      AppState.shared.menuBar.beginSession(surface: .history)
    }

    let id = UUID()
    openingID = id
    openingTask = Task { @MainActor [weak self] in
      guard let self else { return }
      defer {
        if self.openingID == id {
          self.isOpening = false
          self.openingTask = nil
          self.openingID = nil
        }
        if AppState.shared.menuBar.surface != .history {
          AppState.shared.history.releaseTransientMediaCaches()
          AppState.shared.history.scheduleIdleFlush()
        }
      }
      AppState.shared.history.cancelIdleFlush()
      await AppState.shared.history.loadForPopupOpenIfNeeded()
      guard !Task.isCancelled,
            AppState.shared.menuBar.surface == .history else { return }
      AppState.shared.history.startThumbnailBackfillIfNeeded()
      guard AppState.shared.appDelegate?.panel.isPresented != true else { return }
      let initialHeight = height > 0 ? height : Defaults[.windowSize].height
      AppState.shared.appDelegate?.panel.open(height: initialHeight, at: popupPosition)
    }
  }

  @MainActor
  func cancelPendingOpen() {
    openingTask?.cancel()
    openingTask = nil
    openingID = nil
    isOpening = false
    state = .toggle
    KeyboardShortcuts.enable(.popup)
  }

  func reset() {
    openingTask?.cancel()
    openingTask = nil
    openingID = nil
    isOpening = false
    state = .toggle
    KeyboardShortcuts.enable(.popup)
    MainActor.assumeIsolated {
      AppState.shared.menuBar.didClose()
    }
    Task { @MainActor in
      AppState.shared.preview.cancelAutoOpen()
      AppState.shared.preview.state = .closed
      AppState.shared.history.releaseTransientMediaCaches()
      await AppState.shared.history.stopThumbnailBackfill()
      AppState.shared.history.scheduleIdleFlush()
    }
  }

  func close() {
    isOpening = false
    AppState.shared.appDelegate?.panel.close()  // close() calls reset
  }

  func isClosed() -> Bool {
    AppState.shared.appDelegate?.panel.isPresented != true
  }

  func preferredHeight(for newHeight: CGFloat) -> CGFloat {
    var height = newHeight

    var minimumHeight = 0.0
    // If the preview is non-empty make sure the window accomodates for it to be visible.
    if AppState.shared.preview.state.isOpen && AppState.shared.navigator.leadSelection != nil {
      minimumHeight += Self.minimumPreviewHeight
    }
    minimumHeight = max(headerHeight + Self.verticalPadding, minimumHeight)

    height = max(height, minimumHeight)
    height = min(height, Defaults[.windowSize].height)
    return height
  }

  func resize(height: CGFloat) {
    self.height = height + panelChromeHeight + headerHeight + extraTopHeight + extraBottomHeight + footerHeight
    AppState.shared.appDelegate?.panel.verticallyResize(to: preferredHeight(for: self.height))
    needsResize = false
  }

  private func handleFirstKeyDown() {
    if AppState.shared.appDelegate?.panel.isPresented == true,
       AppState.shared.menuBar.surface == .insights {
      MainActor.assumeIsolated {
        AppState.shared.menuBar.switchToHistory()
      }
      state = .opening
      KeyboardShortcuts.disable(.popup)
      return
    }

    if isClosed() {
      open(height: height)
      state = .opening
      KeyboardShortcuts.disable(.popup)  // Handle events via eventsMonitor. Re-enable on popup close
      return
    }

    // Maccy was not opened via shortcut. We assume toggle mode and close it
    close()
  }

  private func handleEvent(_ event: NSEvent) -> NSEvent? {
    switch event.type {
    case .keyDown:
      return handleKeyDown(event)
    case .flagsChanged:
      return handleFlagsChanged(event)
    default:
      return event
    }
  }

  private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
    guard AppState.shared.appDelegate?.panel.isPresented == true else { return event }

    if event.keyCode == 53 {
      close()
      return nil
    }

    let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    if modifiers == .command {
      switch event.charactersIgnoringModifiers {
      case "1":
        MainActor.assumeIsolated {
          AppState.shared.menuBar.switchToHistory()
        }
        return nil
      case "2":
        MainActor.assumeIsolated {
          AppState.shared.menuBar.switchToInsights()
        }
        return nil
      default:
        break
      }
    }

    if isHotKeyCode(Int(event.keyCode)) {
      if let item = History.shared.pressedShortcutItem {
        AppState.shared.navigator.select(item: item)
        Task { @MainActor in
          AppState.shared.history.select(item)
        }
        return nil
      }

      if state == .opening {
        state = .cycle
        // Next 'if' will highlight next item and then return nil
      }

      if state == .cycle {
        AppState.shared.navigator.highlightNext(allowCycle: true)
        return nil
      }

      if state == .toggle && isHotKeyModifiers(event.modifierFlags) {
        close()
        return nil
      }
    }

    return event
  }

  private func handleFlagsChanged(_ event: NSEvent) -> NSEvent? {
    // If we are in cycle mode, releasing modifiers triggers a selection
    if state == .cycle && allModifiersReleased(event) {
      DispatchQueue.main.async {
        AppState.shared.select()
      }
      return nil
    }

    // Otherwise if in opening mode, enter toggle mode
    if state == .opening && allModifiersReleased(event) {
      state = .toggle
      return event
    }

    return event
  }

  private func isHotKeyCode(_ keyCode: Int) -> Bool {
    guard let shortcut = KeyboardShortcuts.Name.popup.shortcut else {
      return false
    }

    return shortcut.key?.rawValue == keyCode
  }

  private func isHotKeyModifiers(_ modifiers: NSEvent.ModifierFlags) -> Bool {
    guard let shortcut = KeyboardShortcuts.Name.popup.shortcut else {
      return false
    }

    return modifiers.intersection(.deviceIndependentFlagsMask) ==
      shortcut.modifiers.intersection(.deviceIndependentFlagsMask)
  }

  private func allModifiersReleased(_ event: NSEvent) -> Bool {
    return event.modifierFlags.isDisjoint(with: .deviceIndependentFlagsMask)
  }
}
