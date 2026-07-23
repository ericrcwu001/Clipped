import Foundation

enum AnalyticsEventKind: String, Codable, Sendable {
  case capture
  case recallCopy
  case recallPaste
  case recallPastePlain

  var isRecall: Bool { self != .capture }
}

enum AnalyticsContentCategory: String, Codable, CaseIterable, Sendable {
  case text
  case image
  case file
  case other
}

struct AnalyticsEventInput: Sendable {
  let idempotencyKey: String
  let occurredAt: Date
  let localDay: Date
  let timezoneIdentifier: String
  let kind: AnalyticsEventKind
  let stableClipID: UUID?
  let sourceBundleID: String?
  let destinationBundleID: String?
  let contentCategory: AnalyticsContentCategory
  let payloadByteCount: Int
  let characterCount: Int
  let sessionID: UUID?
  let attributionConfidence: Double
  let enqueuedAt: Date

  init(
    idempotencyKey: String,
    occurredAt: Date,
    localDay: Date,
    timezoneIdentifier: String,
    kind: AnalyticsEventKind,
    stableClipID: UUID?,
    sourceBundleID: String?,
    destinationBundleID: String?,
    contentCategory: AnalyticsContentCategory,
    payloadByteCount: Int,
    characterCount: Int,
    sessionID: UUID?,
    attributionConfidence: Double,
    enqueuedAt: Date = .now
  ) {
    self.idempotencyKey = idempotencyKey
    self.occurredAt = occurredAt
    self.localDay = localDay
    self.timezoneIdentifier = timezoneIdentifier
    self.kind = kind
    self.stableClipID = stableClipID
    self.sourceBundleID = sourceBundleID
    self.destinationBundleID = destinationBundleID
    self.contentCategory = contentCategory
    self.payloadByteCount = payloadByteCount
    self.characterCount = characterCount
    self.sessionID = sessionID
    self.attributionConfidence = attributionConfidence
    self.enqueuedAt = enqueuedAt
  }
}

enum InsightsPeriod: String, CaseIterable, Identifiable, Sendable {
  case sevenDays
  case thirtyDays
  case oneYear
  case all

  var id: Self { self }
}

struct InsightsActivityPoint: Identifiable, Sendable {
  let date: Date
  let captured: Int
  let recalled: Int

  var id: Date { date }
}

struct InsightsApplicationMetric: Identifiable, Sendable {
  let bundleIdentifier: String
  let count: Int

  var id: String { bundleIdentifier }
}

struct InsightsContentMetric: Identifiable, Sendable {
  let category: AnalyticsContentCategory
  let count: Int

  var id: AnalyticsContentCategory { category }
}

struct InsightsLegacySummary: Sendable {
  let retainedClips: Int
  let representedCaptures: Int
}

struct InsightsSnapshot: Sendable {
  let period: InsightsPeriod
  let captured: Int
  let recalled: Int
  let activeDays: Int
  let currentStreak: Int
  let previousPeriodChange: Double?
  let activity: [InsightsActivityPoint]
  let topApplications: [InsightsApplicationMetric]
  let contentComposition: [InsightsContentMetric]
  let busiestDay: InsightsActivityPoint?
  let exactTrackingStartedAt: Date?
  let legacySummary: InsightsLegacySummary?

  static func empty(period: InsightsPeriod) -> InsightsSnapshot {
    InsightsSnapshot(
      period: period,
      captured: 0,
      recalled: 0,
      activeDays: 0,
      currentStreak: 0,
      previousPeriodChange: nil,
      activity: [],
      topApplications: [],
      contentComposition: AnalyticsContentCategory.allCases.map {
        InsightsContentMetric(category: $0, count: 0)
      },
      busiestDay: nil,
      exactTrackingStartedAt: nil,
      legacySummary: nil
    )
  }
}
