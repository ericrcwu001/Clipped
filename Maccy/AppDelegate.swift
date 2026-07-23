import Defaults
import KeyboardShortcuts
import SwiftData
import SwiftUI

class AppDelegate: NSObject, NSApplicationDelegate {
  var panel: FloatingPanel<MenuBarPanelView>!

  @objc
  private lazy var statusItem: NSStatusItem = {
    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    statusItem.behavior = .removalAllowed
    statusItem.button?.action = #selector(performStatusItemClick)
    statusItem.button?.image = Defaults[.menuIcon].image
    statusItem.button?.imagePosition = .imageLeft
    statusItem.button?.target = self
    return statusItem
  }()

  private var isStatusItemDisabled: Bool {
    Defaults[.ignoreEvents] || Defaults[.enabledPasteboardTypes].isEmpty
  }

  private var statusItemVisibilityObserver: NSKeyValueObservation?
  private var legacySnapshotTask: Task<Void, Never>?
  private var terminationTask: Task<Void, Never>?

  func applicationWillFinishLaunching(_ notification: Notification) { // swiftlint:disable:this function_body_length
    // Bridge FloatingPanel via AppDelegate.
    AppState.shared.appDelegate = self

    // Initialize the store and purge detached payloads before clipboard
    // monitoring can insert another history item.
    let _ = Storage.shared
    let _ = Analytics.shared
    Clipboard.shared.onNewCopy { History.shared.add($0) }
    Clipboard.shared.start()

    Task {
      for await _ in Defaults.updates(.clipboardCheckInterval, initial: false) {
        Clipboard.shared.restart()
      }
    }

    statusItemVisibilityObserver = observe(\.statusItem.isVisible, options: .new) { _, change in
      if let newValue = change.newValue, Defaults[.showInStatusBar] != newValue {
        Defaults[.showInStatusBar] = newValue
      }
    }

    Task {
      for await value in Defaults.updates(.showInStatusBar) {
        statusItem.isVisible = value
      }
    }

    Task {
      for await value in Defaults.updates(.menuIcon, initial: false) {
        statusItem.button?.image = value.image
      }
    }

    synchronizeMenuIconText()
    Task {
      for await value in Defaults.updates(.showRecentCopyInMenuBar) {
        if value {
          statusItem.button?.title = AppState.shared.menuIconText
        } else {
          statusItem.button?.title = ""
        }
      }
    }

    Task {
      for await _ in Defaults.updates(.ignoreEvents) {
        statusItem.button?.appearsDisabled = isStatusItemDisabled
      }
    }

    Task {
      for await _ in Defaults.updates(.enabledPasteboardTypes) {
        statusItem.button?.appearsDisabled = isStatusItemDisabled
      }
    }

    Task {
      for await enabled in Defaults.updates(.semanticSearchEnabled, initial: false) {
        if enabled {
          SemanticIndex.shared.backfillHistory()
        } else {
          await SemanticIndex.shared.disable()
        }
      }
    }

    Task {
      for await enabled in Defaults.updates(.analyticsEnabled, initial: false) where enabled {
        captureLegacyAnalyticsSnapshotIfNeeded()
      }
    }
  }

  @MainActor
  private func captureLegacyAnalyticsSnapshotIfNeeded() {
    guard Defaults[.analyticsEnabled],
          Defaults[.migrations]["2026-07-analytics-legacy-snapshot"] != true,
          legacySnapshotTask == nil else { return }
    let historyContainer = Storage.shared.container
    legacySnapshotTask = Task { @MainActor [weak self] in
      defer { self?.legacySnapshotTask = nil }
      let summary = await LegacyAnalyticsSnapshotLoader(modelContainer: historyContainer).summary()
      guard !Task.isCancelled else { return }
      let persisted = await Analytics.shared.setLegacySnapshot(
        retainedClips: summary.retainedClips,
        representedCaptures: summary.representedCaptures
      )
      if persisted {
        Defaults[.migrations]["2026-07-analytics-legacy-snapshot"] = true
      }
    }
  }

  func applicationDidFinishLaunching(_ aNotification: Notification) {
    migrateUserDefaults()
    captureLegacyAnalyticsSnapshotIfNeeded()
    disableUnusedGlobalHotkeys()

    Task { @MainActor in
      await Analytics.shared.pruneRawEvents()
    }

    panel = FloatingPanel(
      contentRect: NSRect(origin: .zero, size: Defaults[.windowSize]),
      identifier: Bundle.main.bundleIdentifier ?? "org.ericwu.Clipped",
      statusBarButton: statusItem.button,
      onClose: { AppState.shared.popup.reset() }
    ) {
      MenuBarPanelView()
    }

    Task { @MainActor in
      try? await Task.sleep(for: .seconds(5))
      SemanticIndex.shared.backfillHistory()
    }
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if panel.isPresented {
      AppState.shared.popup.close()
    } else {
      AppState.shared.popup.open(height: AppState.shared.popup.height)
    }
    return true
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard terminationTask == nil else { return .terminateLater }

    if Defaults[.clearOnQuit] {
      AppState.shared.history.clear()
    }
    terminationTask = Task { @MainActor [weak self] in
      await AppState.shared.history.awaitPendingSidecarMutations()
      self?.terminationTask = nil
      sender.reply(toApplicationShouldTerminate: true)
    }
    return .terminateLater
  }

  private func migrateUserDefaults() {
    if Defaults[.migrations]["2024-07-01-version-2"] != true {
      // Start 2.x from scratch.
      Defaults.reset(.migrations)

      // Inverse hide* configuration keys.
      Defaults[.showFooter] = !UserDefaults.standard.bool(forKey: "hideFooter")
      Defaults[.showSearch] = !UserDefaults.standard.bool(forKey: "hideSearch")
      Defaults[.showTitle] = !UserDefaults.standard.bool(forKey: "hideTitle")
      UserDefaults.standard.removeObject(forKey: "hideFooter")
      UserDefaults.standard.removeObject(forKey: "hideSearch")
      UserDefaults.standard.removeObject(forKey: "hideTitle")

      Defaults[.migrations]["2024-07-01-version-2"] = true
    }

    if Defaults[.migrations]["2026-07-semantic-search-default"] != true {
      Defaults[.semanticSearchEnabled] = true
      Defaults[.searchMode] = .semantic
      Defaults[.migrations]["2026-07-semantic-search-default"] = true
    }

    // The following defaults are not used in Maccy 2.x
    // and should be removed in 3.x.
    // - LaunchAtLogin__hasMigrated
    // - avoidTakingFocus
    // - saratovSeparator
    // - maxMenuItemLength
    // - maxMenuItems
  }

  @objc
  private func performStatusItemClick() {
    if let event = NSApp.currentEvent {
      let modifierFlags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

      if modifierFlags.contains(.option) {
        Defaults[.ignoreEvents].toggle()

        if modifierFlags.contains(.shift) {
          Defaults[.ignoreOnlyNextEvent] = Defaults[.ignoreEvents]
        }

        return
      }
    }

    MainActor.assumeIsolated {
      AppState.shared.menuBar.toggleInsights()
    }
  }

  private func synchronizeMenuIconText() {
    _ = withObservationTracking {
      AppState.shared.menuIconText
    } onChange: {
      DispatchQueue.main.async {
        if Defaults[.showRecentCopyInMenuBar] {
          self.statusItem.button?.title = AppState.shared.menuIconText
        }
        self.synchronizeMenuIconText()
      }
    }
  }

  private func disableUnusedGlobalHotkeys() {
    let names: [KeyboardShortcuts.Name] = [.delete, .pin]
    KeyboardShortcuts.disable(names)

    NotificationCenter.default.addObserver(
      forName: Notification.Name("KeyboardShortcuts_shortcutByNameDidChange"),
      object: nil,
      queue: nil
    ) { notification in
      if let name = notification.userInfo?["name"] as? KeyboardShortcuts.Name, names.contains(name) {
        KeyboardShortcuts.disable(name)
      }
    }
  }
}
