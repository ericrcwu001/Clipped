import AppKit
import Charts
import Defaults
import Observation
import SwiftUI

enum MenuBarSurface: Equatable, Sendable {
  case none
  case history
  case insights
}

@Observable
final class MenuBarPanelCoordinator {
  var surface: MenuBarSurface = .none
  private(set) var destinationBundleIdentifier: String?
  private(set) var sessionID: UUID?
  private var activationTask: Task<Void, Never>?

  @MainActor
  func beginSession(surface: MenuBarSurface) {
    activationTask?.cancel()
    activationTask = nil
    self.surface = surface
    sessionID = UUID()
    let application = NSWorkspace.shared.frontmostApplication
    if application?.bundleIdentifier != Bundle.main.bundleIdentifier {
      destinationBundleIdentifier = application?.bundleIdentifier
    } else {
      destinationBundleIdentifier = nil
    }
  }

  @MainActor
  func didClose() {
    activationTask?.cancel()
    activationTask = nil
    surface = .none
    destinationBundleIdentifier = nil
    sessionID = nil
  }

  @MainActor
  func toggleInsights() {
    guard let panel = AppState.shared.appDelegate?.panel else { return }
    if panel.isPresented && surface == .insights {
      AppState.shared.popup.close()
      return
    }

    if !panel.isPresented {
      AppState.shared.popup.cancelPendingOpen()
      beginSession(surface: .insights)
      activateInsights()
      panel.open(size: Defaults[.insightsWindowSize], at: .statusItem)
    } else {
      switchToInsights()
    }
  }

  @MainActor
  func switchToInsights() {
    activateInsights()
    AppState.shared.appDelegate?.panel.resize(
      to: Defaults[.insightsWindowSize],
      at: .statusItem
    )
  }

  @MainActor
  private func activateInsights() {
    surface = .insights
    AppState.shared.preview.cancelAutoOpen()
    AppState.shared.preview.state = .closed
    AppState.shared.history.releaseTransientMediaCaches()
    let previous = activationTask
    previous?.cancel()
    activationTask = Task { @MainActor [weak self] in
      await previous?.value
      guard self?.surface == .insights else { return }
      await AppState.shared.history.stopThumbnailBackfill()
      guard self?.surface == .insights, !Task.isCancelled else { return }
      // A canceled History load may have repopulated decorators after the
      // eager release above. Release once more after it has fully unwound.
      AppState.shared.history.releaseTransientMediaCaches()
      AppState.shared.history.scheduleIdleFlush()
    }
  }

  @MainActor
  func switchToHistory() {
    if AppState.shared.appDelegate?.panel.isPresented != true {
      AppState.shared.popup.open(height: AppState.shared.popup.height)
      return
    }

    surface = .history
    AppState.shared.history.cancelIdleFlush()
    let previous = activationTask
    previous?.cancel()
    activationTask = Task { @MainActor [weak self] in
      await previous?.value
      guard self?.surface == .history, !Task.isCancelled else { return }
      await AppState.shared.history.loadForPopupOpenIfNeeded()
      guard self?.surface == .history,
            AppState.shared.appDelegate?.panel.isPresented == true,
            !Task.isCancelled else { return }
      AppState.shared.history.startThumbnailBackfillIfNeeded()
    }
    AppState.shared.appDelegate?.panel.resize(
      to: Defaults[.windowSize],
      at: .statusItem
    )
  }
}

@MainActor
@Observable
final class InsightsViewModel {
  var period: InsightsPeriod = .thirtyDays
  var snapshot: InsightsSnapshot
  var isLoading = false
  var errorMessage: String?
  private var requestID = UUID()
  private var reloadTask: Task<Void, Never>?

  init(snapshot: InsightsSnapshot = .empty(period: .thirtyDays)) {
    self.snapshot = snapshot
  }

  func load() async {
    let currentRequest = UUID()
    requestID = currentRequest
    isLoading = true
    errorMessage = nil
    let next = await Analytics.shared.snapshot(period: period)
    guard requestID == currentRequest, !Task.isCancelled else { return }
    if let error = Analytics.shared.lastError {
      errorMessage = error.localizedDescription
      isLoading = false
      return
    }
    snapshot = next
    isLoading = false
  }

  func reloadAfterCommit() {
    reloadTask?.cancel()
    reloadTask = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(250))
      guard !Task.isCancelled else { return }
      await self?.load()
    }
  }
}

struct MenuBarPanelView: View {
  @State private var appState = AppState.shared

  var body: some View {
    ZStack {
      if #available(macOS 26.0, *) {
        GlassEffectView()
      } else {
        VisualEffectView()
      }

      VStack(spacing: 0) {
        if appState.menuBar.surface != .none {
          PanelRouteBar()
          Divider()

          switch appState.menuBar.surface {
          case .none:
            EmptyView()
          case .history:
            ContentView()
          case .insights:
            InsightsView()
          }
        }
      }
    }
    .environment(appState)
  }
}

private struct PanelRouteBar: View {
  @State private var appState = AppState.shared

  var body: some View {
    HStack(spacing: 4) {
      routeButton("History", surface: .history) {
        appState.menuBar.switchToHistory()
      }
      routeButton("Insights", surface: .insights) {
        appState.menuBar.switchToInsights()
      }

      Spacer()

      Button {
        appState.openPreferences()
      } label: {
        Image(systemName: "gearshape")
          .frame(width: 28, height: 28)
          .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .help("Settings")
    }
    .padding(.horizontal, 12)
    .frame(height: 48)
    .background(.clear)
    .readHeight(appState, into: \.popup.panelChromeHeight)
  }

  private func routeButton(
    _ title: LocalizedStringKey,
    surface: MenuBarSurface,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Text(title)
        .font(.system(size: 13, weight: .medium))
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background {
          if appState.menuBar.surface == surface {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
              .fill(.primary.opacity(0.08))
          }
        }
        .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(appState.menuBar.surface == surface ? .isSelected : [])
  }
}

struct InsightsView: View {
  @Default(.analyticsEnabled) private var analyticsEnabled
  @State private var viewModel: InsightsViewModel
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

  @MainActor
  init(viewModel: InsightsViewModel? = nil) {
    _viewModel = State(initialValue: viewModel ?? InsightsViewModel())
  }

  var body: some View {
    Group {
      if !analyticsEnabled {
        InsightsStateView(
          symbol: "chart.xyaxis.line",
          title: "Insights are paused",
          message: String(localized: "Enable local analytics in Settings to continue your clipboard story.")
        )
      } else if viewModel.isLoading,
                viewModel.snapshot.exactTrackingStartedAt == nil,
                viewModel.snapshot.legacySummary == nil {
        loadingView
      } else if let errorMessage = viewModel.errorMessage,
                viewModel.snapshot.exactTrackingStartedAt == nil,
                viewModel.snapshot.legacySummary == nil {
        InsightsErrorState(message: errorMessage) {
          Task { await viewModel.load() }
        }
      } else if viewModel.snapshot.exactTrackingStartedAt == nil,
                let legacy = viewModel.snapshot.legacySummary {
        LegacyInsightsState(
          summary: legacy,
          errorMessage: viewModel.errorMessage
        ) {
          Task { await viewModel.load() }
        }
      } else if viewModel.snapshot.exactTrackingStartedAt == nil,
                viewModel.snapshot.captured == 0,
                viewModel.snapshot.legacySummary == nil {
        InsightsStateView(
          symbol: "chart.bar.xaxis",
          title: "Your story starts with the next copy",
          message: String(localized: "Clipped records counts and application metadata locally—never clipboard contents.")
        )
      } else {
        dashboard
      }
    }
    .background(reduceTransparency ? Color(nsColor: .windowBackgroundColor) : .clear)
    .task(id: viewModel.period) {
      await viewModel.load()
    }
    .onReceive(NotificationCenter.default.publisher(for: .analyticsDidChange)) { _ in
      viewModel.reloadAfterCommit()
    }
  }

  private var dashboard: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: InsightsStyle.majorGap) {
        if let errorMessage = viewModel.errorMessage {
          InlineErrorBanner(message: errorMessage) {
            Task { await viewModel.load() }
          }
        }
        heading
        ActivityHero(snapshot: viewModel.snapshot)
        SecondaryMetricStrip(snapshot: viewModel.snapshot)
        ApplicationRanking(metrics: viewModel.snapshot.topApplications)
        ContentComposition(metrics: viewModel.snapshot.contentComposition)
        footnotes
      }
      .padding(InsightsStyle.contentInset)
    }
  }

  private var heading: some View {
    HStack(alignment: .firstTextBaseline) {
      VStack(alignment: .leading, spacing: 3) {
        Text("Your Clipboard")
          .font(.system(size: 17, weight: .semibold))
        if let start = viewModel.snapshot.exactTrackingStartedAt {
          Text("Exact tracking since \(start.formatted(date: .abbreviated, time: .omitted))")
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
        }
      }
      Spacer()
      Picker("Period", selection: $viewModel.period) {
        Text("Last 7 days").tag(InsightsPeriod.sevenDays)
        Text("Last 30 days").tag(InsightsPeriod.thirtyDays)
        Text("Last year").tag(InsightsPeriod.oneYear)
        Text("All time").tag(InsightsPeriod.all)
      }
      .labelsHidden()
      .frame(width: 120)
    }
  }

  private var footnotes: some View {
    VStack(alignment: .leading, spacing: 6) {
      if let busiest = viewModel.snapshot.busiestDay {
        Text("Busiest day · \(busiest.date.formatted(date: .abbreviated, time: .omitted)) · \(busiest.captured.formatted()) copies")
          .font(.system(size: 11, weight: .medium))
      }
      if let legacy = viewModel.snapshot.legacySummary {
        Text("Before exact tracking: \(legacy.retainedClips.formatted()) retained clips representing at least \(legacy.representedCaptures.formatted()) copies.")
          .font(.system(size: 10))
          .foregroundStyle(.secondary)
      }
      Text("Counts and application metadata stay on this Mac.")
        .font(.system(size: 10))
        .foregroundStyle(.secondary)
    }
  }

  private var loadingView: some View {
    VStack(alignment: .leading, spacing: 18) {
      RoundedRectangle(cornerRadius: 5).frame(width: 160, height: 20)
      RoundedRectangle(cornerRadius: 12).frame(height: 220)
      RoundedRectangle(cornerRadius: 5).frame(height: 64)
      RoundedRectangle(cornerRadius: 5).frame(height: 120)
    }
    .foregroundStyle(.secondary.opacity(0.12))
    .padding(InsightsStyle.contentInset)
    .redacted(reason: .placeholder)
  }
}

private enum InsightsStyle {
  static let contentInset: CGFloat = 18
  static let majorGap: CGFloat = 18
  static let normalGap: CGFloat = 12
  static let tightGap: CGFloat = 6
  static let heroRadius: CGFloat = 12
  static let accent = Color.indigo
}

private struct ActivityHero: View {
  let snapshot: InsightsSnapshot
  @State private var selectedDate: Date?
  @Environment(\.colorSchemeContrast) private var colorSchemeContrast

  private var selectedPoint: InsightsActivityPoint? {
    guard let selectedDate else { return nil }
    return snapshot.activity.min {
      abs($0.date.timeIntervalSince(selectedDate)) < abs($1.date.timeIntervalSince(selectedDate))
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .firstTextBaseline) {
        Text(snapshot.captured.formatted())
          .font(.system(size: 40, weight: .semibold))
          .monospacedDigit()
        Text("copies")
          .font(.system(size: 14))
          .foregroundStyle(.secondary)
        Spacer()
        if let change = snapshot.previousPeriodChange {
          Text(change, format: .percent.precision(.fractionLength(0)))
            .font(.system(size: 12, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
      }

      Chart {
        ForEach(snapshot.activity) { point in
          if snapshot.period == .sevenDays || snapshot.period == .thirtyDays {
            BarMark(
              x: .value("Date", point.date),
              y: .value("Copies", point.captured)
            )
            .foregroundStyle(InsightsStyle.accent.opacity(
              selectedPoint?.id == point.id
                ? 1
                : (colorSchemeContrast == .increased ? 0.85 : 0.55)
            ))
            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
          } else {
            AreaMark(
              x: .value("Date", point.date),
              y: .value("Copies", point.captured)
            )
            .foregroundStyle(InsightsStyle.accent.opacity(
              colorSchemeContrast == .increased ? 0.22 : 0.12
            ))
            LineMark(
              x: .value("Date", point.date),
              y: .value("Copies", point.captured)
            )
            .lineStyle(.init(lineWidth: colorSchemeContrast == .increased ? 3 : 2))
            .foregroundStyle(InsightsStyle.accent)
          }
        }

        if let selectedPoint {
          RuleMark(x: .value("Selected", selectedPoint.date))
            .foregroundStyle(.secondary.opacity(0.5))
            .annotation(position: .top, overflowResolution: .init(x: .fit, y: .disabled)) {
              Text("\(selectedPoint.date.formatted(date: .abbreviated, time: .omitted)) · \(selectedPoint.captured)")
                .font(.system(size: 10, weight: .medium))
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(.regularMaterial, in: .rect(cornerRadius: 6))
            }
        }
      }
      .chartXSelection(value: $selectedDate)
      .chartYAxis {
        AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) {
          AxisGridLine().foregroundStyle(.secondary.opacity(0.12))
          AxisValueLabel().font(.system(size: 9))
        }
      }
      .chartXAxis {
        AxisMarks(values: .automatic(desiredCount: 4)) {
          if snapshot.period == .all {
            AxisValueLabel(format: .dateTime.year().month(.abbreviated))
              .font(.system(size: 10))
          } else if snapshot.period == .oneYear {
            AxisValueLabel(format: .dateTime.month(.abbreviated))
              .font(.system(size: 10))
          } else {
            AxisValueLabel(format: .dateTime.month(.abbreviated).day())
              .font(.system(size: 10))
          }
        }
      }
      .chartOverlay { _ in
        if snapshot.captured == 0 {
          Text("No copies in this period")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)
        }
      }
      .frame(height: 145)
      .focusable()
      .onMoveCommand(perform: moveSelection)
      .accessibilityLabel(chartAccessibilityLabel)
    }
    .padding(16)
    .background {
      RoundedRectangle(cornerRadius: InsightsStyle.heroRadius, style: .continuous)
        .fill(Color(nsColor: .controlBackgroundColor).opacity(0.42))
    }
    .overlay {
      RoundedRectangle(cornerRadius: InsightsStyle.heroRadius, style: .continuous)
        .stroke(
          Color(nsColor: .separatorColor).opacity(colorSchemeContrast == .increased ? 1 : 0.5),
          lineWidth: colorSchemeContrast == .increased ? 1 : 0.5
        )
    }
  }

  private var chartAccessibilityLabel: String {
    guard let busiestDay = snapshot.busiestDay else {
      return "\(snapshot.captured) copies in the selected period"
    }
    return "\(snapshot.captured) copies in the selected period. Busiest day was \(busiestDay.date.formatted(date: .abbreviated, time: .omitted)) with \(busiestDay.captured) copies."
  }

  private func moveSelection(_ direction: MoveCommandDirection) {
    guard !snapshot.activity.isEmpty else { return }
    let currentIndex = selectedPoint.flatMap { selected in
      snapshot.activity.firstIndex { $0.id == selected.id }
    }
    let nextIndex: Int
    switch direction {
    case .left, .up:
      nextIndex = max(0, (currentIndex ?? snapshot.activity.count) - 1)
    case .right, .down:
      nextIndex = min(snapshot.activity.count - 1, (currentIndex ?? -1) + 1)
    default:
      return
    }
    selectedDate = snapshot.activity[nextIndex].date
  }
}

private struct SecondaryMetricStrip: View {
  let snapshot: InsightsSnapshot

  var body: some View {
    HStack(spacing: 0) {
      metric(snapshot.recalled, label: "Reused")
      Divider().frame(height: 40)
      metric(snapshot.activeDays, label: "Active days")
      Divider().frame(height: 40)
      metric(snapshot.currentStreak, label: "Day streak")
    }
    .frame(height: 64)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(snapshot.recalled) reused, \(snapshot.activeDays) active days, \(snapshot.currentStreak) day streak")
  }

  private func metric(_ value: Int, label: String) -> some View {
    VStack(spacing: 3) {
      Text(value.formatted())
        .font(.system(size: 20, weight: .semibold))
        .monospacedDigit()
      Text(label)
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity)
  }
}

private struct ApplicationRanking: View {
  let metrics: [InsightsApplicationMetric]

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Top source apps")
        .font(.system(size: 13, weight: .semibold))
      if metrics.isEmpty {
        Text("No copied items in this period")
          .font(.system(size: 11))
          .foregroundStyle(.secondary)
      } else {
        ForEach(metrics.prefix(4)) { metric in
          applicationRow(metric)
        }
      }
    }
  }

  private func applicationRow(_ metric: InsightsApplicationMetric) -> some View {
    let maximum = max(1, metrics.first?.count ?? 1)
    let appImage = ApplicationImageCache.shared.getImage(bundleIdentifier: metric.bundleIdentifier)
    let name = NSWorkspace.shared.urlForApplication(withBundleIdentifier: metric.bundleIdentifier)
      .map { NSWorkspace.shared.applicationName(url: $0) } ?? metric.bundleIdentifier

    return HStack(spacing: 8) {
      AppImageView(appImage: appImage, size: CGSize(width: 22, height: 22))
      Text(name)
        .font(.system(size: 12))
        .lineLimit(1)
        .truncationMode(.middle)
        .frame(width: 105, alignment: .leading)
      GeometryReader { proxy in
        ZStack(alignment: .leading) {
          Capsule().fill(.secondary.opacity(0.08))
          Capsule()
            .fill(InsightsStyle.accent.opacity(0.72))
            .frame(width: proxy.size.width * CGFloat(metric.count) / CGFloat(maximum))
        }
      }
      .frame(height: 6)
      Text(metric.count.formatted())
        .font(.system(size: 11))
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .frame(width: 48, alignment: .trailing)
    }
    .frame(height: 30)
  }
}

private struct ContentComposition: View {
  let metrics: [InsightsContentMetric]

  private var total: Int { max(1, metrics.reduce(0) { $0 + $1.count }) }

  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      Text("Content")
        .font(.system(size: 13, weight: .semibold))
      if metrics.allSatisfy({ $0.count == 0 }) {
        Text("No copied items in this period")
          .font(.system(size: 11))
          .foregroundStyle(.secondary)
      } else {
        GeometryReader { proxy in
          HStack(spacing: 1) {
            ForEach(metrics.filter { $0.count > 0 }) { metric in
              Rectangle()
                .fill(color(for: metric.category))
                .frame(width: proxy.size.width * CGFloat(metric.count) / CGFloat(total))
            }
          }
          .clipShape(.capsule)
        }
        .frame(height: 8)
        HStack(spacing: 12) {
          ForEach(metrics.filter { $0.count > 0 }) { metric in
            HStack(spacing: 4) {
              Circle().fill(color(for: metric.category)).frame(width: 6, height: 6)
              Text("\(label(for: metric.category)) \(Double(metric.count) / Double(total), format: .percent.precision(.fractionLength(0)))")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            }
          }
        }
      }
    }
  }

  private func color(for category: AnalyticsContentCategory) -> Color {
    switch category {
    case .text: InsightsStyle.accent
    case .image: .cyan
    case .file: .orange
    case .other: .gray
    }
  }

  private func label(for category: AnalyticsContentCategory) -> String {
    switch category {
    case .text: String(localized: "Text")
    case .image: String(localized: "Images")
    case .file: String(localized: "Files")
    case .other: String(localized: "Other")
    }
  }
}

private struct LegacyInsightsState: View {
  let summary: InsightsLegacySummary
  let errorMessage: String?
  let retry: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 22) {
      if let errorMessage {
        InlineErrorBanner(message: errorMessage, retry: retry)
      }
      VStack(alignment: .leading, spacing: 5) {
        Text("Your Clipboard")
          .font(.system(size: 17, weight: .semibold))
        Text("A snapshot from before exact tracking began")
          .font(.system(size: 11))
          .foregroundStyle(.secondary)
      }

      VStack(alignment: .leading, spacing: 6) {
        Text(summary.representedCaptures.formatted())
          .font(.system(size: 44, weight: .semibold))
          .monospacedDigit()
        Text("prior copies represented")
          .font(.system(size: 14))
          .foregroundStyle(.secondary)
      }

      Divider()

      HStack(alignment: .firstTextBaseline) {
        Text(summary.retainedClips.formatted())
          .font(.system(size: 24, weight: .semibold))
          .monospacedDigit()
        Text("clips retained when analytics started")
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
      }

      Text("Exact charts and application breakdowns will grow from your next copy. This lifetime snapshot remains available until you reset analytics.")
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .padding(InsightsStyle.contentInset)
    .accessibilityElement(children: .combine)
  }
}

private struct InsightsErrorState: View {
  let message: String
  let retry: () -> Void

  var body: some View {
    VStack(spacing: 12) {
      InsightsStateView(
        symbol: "exclamationmark.arrow.triangle.2.circlepath",
        title: "Insights are unavailable",
        message: message
      )
      Button("Try Again", action: retry)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

private struct InlineErrorBanner: View {
  let message: String
  let retry: () -> Void

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "exclamationmark.triangle")
      Text(message)
        .font(.system(size: 11))
        .lineLimit(2)
      Spacer()
      Button("Retry", action: retry)
        .buttonStyle(.link)
    }
    .foregroundStyle(.secondary)
    .padding(10)
    .background(.secondary.opacity(0.08), in: .rect(cornerRadius: 8))
  }
}

private struct InsightsStateView: View {
  let symbol: String
  let title: LocalizedStringKey
  let message: String

  var body: some View {
    VStack(spacing: 10) {
      Image(systemName: symbol)
        .font(.system(size: 30, weight: .light))
        .foregroundStyle(.secondary)
      Text(title)
        .font(.system(size: 17, weight: .semibold))
      Text(message)
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .frame(maxWidth: 320)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .padding(30)
  }
}

extension Notification.Name {
  static let analyticsDidChange = Notification.Name("ClippedAnalyticsDidChange")
}

#Preview("Insights") {
  let calendar = Calendar.current
  let points = (0..<30).map { offset in
    InsightsActivityPoint(
      date: calendar.date(byAdding: .day, value: -29 + offset, to: .now)!,
      captured: 12 + ((offset * 17) % 53),
      recalled: 3 + ((offset * 7) % 19)
    )
  }
  let snapshot = InsightsSnapshot(
    period: .thirtyDays,
    captured: points.reduce(0) { $0 + $1.captured },
    recalled: points.reduce(0) { $0 + $1.recalled },
    activeDays: 27,
    currentStreak: 8,
    previousPeriodChange: 0.12,
    activity: points,
    topApplications: [
      .init(bundleIdentifier: "org.mozilla.firefox", count: 428),
      .init(bundleIdentifier: "com.openai.codex", count: 281),
      .init(bundleIdentifier: "com.apple.dt.Xcode", count: 144),
      .init(bundleIdentifier: "com.apple.finder", count: 82)
    ],
    contentComposition: [
      .init(category: .text, count: 76),
      .init(category: .image, count: 15),
      .init(category: .file, count: 9)
    ],
    busiestDay: points.max { $0.captured < $1.captured },
    exactTrackingStartedAt: calendar.date(byAdding: .day, value: -90, to: .now),
    legacySummary: .init(retainedClips: 309, representedCaptures: 443)
  )
  InsightsView(viewModel: InsightsViewModel(snapshot: snapshot))
    .frame(width: 540, height: 592)
}
