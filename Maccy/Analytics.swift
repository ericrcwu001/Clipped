// swiftlint:disable file_length type_body_length function_body_length cyclomatic_complexity
import Foundation
import SwiftData

// Analytics intentionally lives in a store separate from clipboard history.
// No clipboard payload, title, search query, or window title is persisted here.

@Model
final class AnalyticsRawEvent {
  @Attribute(.unique) var idempotencyKey: String
  var occurredAt: Date
  var dayOrdinal: Int
  var timezoneIdentifier: String
  var kindRawValue: String
  var stableClipID: UUID?
  var sourceBundleID: String?
  var destinationBundleID: String?
  var contentCategoryRawValue: String
  var payloadByteCount: Int64
  var characterCount: Int
  var sessionID: UUID?
  var attributionConfidence: Double

  init(input: AnalyticsEventInput, dayOrdinal: Int) {
    idempotencyKey = input.idempotencyKey
    occurredAt = input.occurredAt
    self.dayOrdinal = dayOrdinal
    timezoneIdentifier = input.timezoneIdentifier
    kindRawValue = input.kind.rawValue
    stableClipID = input.stableClipID
    sourceBundleID = input.sourceBundleID
    destinationBundleID = input.destinationBundleID
    contentCategoryRawValue = input.contentCategory.rawValue
    payloadByteCount = Int64(max(0, input.payloadByteCount))
    characterCount = max(0, input.characterCount)
    sessionID = input.sessionID
    attributionConfidence = min(max(input.attributionConfidence, 0), 1)
  }
}

// Receipts live for twice the 90-day raw-event window so realistic retries
// cannot increment lifetime aggregates after their raw event is pruned,
// while still keeping this per-event table bounded.
@Model
final class AnalyticsEventReceipt {
  @Attribute(.unique) var idempotencyKey: String
  var occurredAt: Date

  init(idempotencyKey: String, occurredAt: Date) {
    self.idempotencyKey = idempotencyKey
    self.occurredAt = occurredAt
  }
}

@Model
final class AnalyticsDailyAggregate {
  @Attribute(.unique) var key: String
  var dayOrdinal: Int
  var captured: Int
  var recalled: Int
  var payloadByteCount: Int64
  var characterCount: Int64

  init(dayOrdinal: Int) {
    key = String(dayOrdinal)
    self.dayOrdinal = dayOrdinal
    captured = 0
    recalled = 0
    payloadByteCount = 0
    characterCount = 0
  }
}

@Model
final class AnalyticsApplicationAggregate {
  @Attribute(.unique) var key: String
  var dayOrdinal: Int
  var bundleIdentifier: String
  var captured: Int
  var recalled: Int

  init(dayOrdinal: Int, bundleIdentifier: String) {
    key = "\(dayOrdinal)|\(bundleIdentifier)"
    self.dayOrdinal = dayOrdinal
    self.bundleIdentifier = bundleIdentifier
    captured = 0
    recalled = 0
  }
}

@Model
final class AnalyticsContentAggregate {
  @Attribute(.unique) var key: String
  var dayOrdinal: Int
  var categoryRawValue: String
  var captured: Int
  var recalled: Int

  init(dayOrdinal: Int, category: AnalyticsContentCategory) {
    key = "\(dayOrdinal)|\(category.rawValue)"
    self.dayOrdinal = dayOrdinal
    categoryRawValue = category.rawValue
    captured = 0
    recalled = 0
  }
}

@Model
final class AnalyticsFlowAggregate {
  @Attribute(.unique) var key: String
  var dayOrdinal: Int
  var sourceBundleID: String
  var destinationBundleID: String
  var count: Int

  init(dayOrdinal: Int, sourceBundleID: String, destinationBundleID: String) {
    key = "\(dayOrdinal)|\(sourceBundleID)|\(destinationBundleID)"
    self.dayOrdinal = dayOrdinal
    self.sourceBundleID = sourceBundleID
    self.destinationBundleID = destinationBundleID
    count = 0
  }
}

// A stable clip UUID is not clipboard content. This compact aggregate lets
// semantic search use local app affinity without keeping raw usage events.
@Model
final class AnalyticsClipAffinityAggregate {
  @Attribute(.unique) var key: String
  var stableClipID: UUID
  var destinationBundleID: String?
  var recallCount: Int
  var lastRecalledAt: Date

  init(stableClipID: UUID, destinationBundleID: String?, recalledAt: Date) {
    let destinationKey = destinationBundleID ?? "*"
    key = "\(stableClipID.uuidString)|\(destinationKey)"
    self.stableClipID = stableClipID
    self.destinationBundleID = destinationBundleID
    recallCount = 0
    lastRecalledAt = recalledAt
  }
}

@Model
final class AnalyticsLifetimeAggregate {
  @Attribute(.unique) var key: String
  var captured: Int
  var recalled: Int
  var payloadByteCount: Int64
  var characterCount: Int64
  var firstEventAt: Date?
  var lastEventAt: Date?

  init() {
    key = "lifetime"
    captured = 0
    recalled = 0
    payloadByteCount = 0
    characterCount = 0
  }
}

@Model
final class AnalyticsMetadata {
  @Attribute(.unique) var key: String
  var schemaVersion: Int
  var exactTrackingStartedAt: Date?
  var lastRawEventPrunedAt: Date?

  init() {
    key = "metadata"
    schemaVersion = 1
  }
}

@Model
final class AnalyticsLegacySnapshot {
  @Attribute(.unique) var key: String
  var capturedAt: Date
  var retainedClips: Int
  var representedCaptures: Int

  init(capturedAt: Date, retainedClips: Int, representedCaptures: Int) {
    key = "legacy"
    self.capturedAt = capturedAt
    self.retainedClips = max(0, retainedClips)
    self.representedCaptures = max(0, representedCaptures)
  }
}

private enum AnalyticsDay {
  static var utcCalendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar
  }

  static func ordinal(localDay: Date, timezoneIdentifier: String) -> Int {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: timezoneIdentifier) ?? .current
    let components = calendar.dateComponents([.year, .month, .day], from: localDay)
    let canonicalDay = utcCalendar.date(from: components) ?? localDay
    return Int(floor(canonicalDay.timeIntervalSinceReferenceDate / 86_400))
  }

  static func ordinal(containing date: Date, timeZone: TimeZone) -> Int {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let components = calendar.dateComponents([.year, .month, .day], from: date)
    let canonicalDay = utcCalendar.date(from: components) ?? date
    return Int(floor(canonicalDay.timeIntervalSinceReferenceDate / 86_400))
  }

  static func date(for ordinal: Int, timeZone: TimeZone) -> Date {
    let canonical = Date(timeIntervalSinceReferenceDate: TimeInterval(ordinal) * 86_400)
    let components = utcCalendar.dateComponents([.year, .month, .day], from: canonical)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    return calendar.date(from: components) ?? canonical
  }
}

@ModelActor
actor LegacyAnalyticsSnapshotLoader {
  func summary() -> (retainedClips: Int, representedCaptures: Int) {
    let items = (try? modelContext.fetch(FetchDescriptor<HistoryItem>())) ?? []
    return (
      retainedClips: items.count,
      representedCaptures: items.reduce(0) { $0 + max(1, $1.numberOfCopies) }
    )
  }
}

@ModelActor
actor AnalyticsStore {
  private static let rawRetentionDays = 90
  private static let receiptRetentionDays = 180
  private var lastResetAt: Date?
  private var lastRawClearAt: Date?
  private var deletedAtByStableID: [UUID: Date] = [:]

  @discardableResult
  func record(_ input: AnalyticsEventInput) throws -> Bool {
    if let lastResetAt, input.enqueuedAt <= lastResetAt { return false }
    if let lastRawClearAt, input.enqueuedAt <= lastRawClearAt { return false }
    if let stableClipID = input.stableClipID,
       let deletedAt = deletedAtByStableID[stableClipID],
       input.enqueuedAt <= deletedAt {
      return false
    }
    let idempotencyKey = input.idempotencyKey
    var receiptDescriptor = FetchDescriptor<AnalyticsEventReceipt>(
      predicate: #Predicate { $0.idempotencyKey == idempotencyKey }
    )
    receiptDescriptor.fetchLimit = 1
    guard try modelContext.fetch(receiptDescriptor).isEmpty else { return false }

    let dayOrdinal = AnalyticsDay.ordinal(
      localDay: input.localDay,
      timezoneIdentifier: input.timezoneIdentifier
    )

    try modelContext.transaction {
      modelContext.insert(AnalyticsEventReceipt(
        idempotencyKey: input.idempotencyKey,
        occurredAt: input.occurredAt
      ))
      modelContext.insert(AnalyticsRawEvent(input: input, dayOrdinal: dayOrdinal))

      let daily = try dailyAggregate(dayOrdinal: dayOrdinal)
      let content = try contentAggregate(
        dayOrdinal: dayOrdinal,
        category: input.contentCategory
      )
      let lifetime = try lifetimeAggregate()
      let metadata = try metadata()

      if input.kind == .capture {
        daily.captured += 1
        content.captured += 1
        lifetime.captured += 1
        if let sourceBundleID = normalizedBundleID(input.sourceBundleID) {
          try applicationAggregate(
            dayOrdinal: dayOrdinal,
            bundleIdentifier: sourceBundleID
          ).captured += 1
        }
      } else {
        daily.recalled += 1
        content.recalled += 1
        lifetime.recalled += 1
        if let destinationBundleID = normalizedBundleID(input.destinationBundleID) {
          try applicationAggregate(
            dayOrdinal: dayOrdinal,
            bundleIdentifier: destinationBundleID
          ).recalled += 1
        }

        if let stableClipID = input.stableClipID {
          try incrementAffinity(
            stableClipID: stableClipID,
            destinationBundleID: nil,
            occurredAt: input.occurredAt
          )
          if let destinationBundleID = normalizedBundleID(input.destinationBundleID) {
            try incrementAffinity(
              stableClipID: stableClipID,
              destinationBundleID: destinationBundleID,
              occurredAt: input.occurredAt
            )
          }
        }

        if let sourceBundleID = normalizedBundleID(input.sourceBundleID),
           let destinationBundleID = normalizedBundleID(input.destinationBundleID) {
          try flowAggregate(
            dayOrdinal: dayOrdinal,
            sourceBundleID: sourceBundleID,
            destinationBundleID: destinationBundleID
          ).count += 1
        }
      }

      let payloadByteCount = Int64(max(0, input.payloadByteCount))
      let characterCount = Int64(max(0, input.characterCount))
      daily.payloadByteCount += payloadByteCount
      daily.characterCount += characterCount
      lifetime.payloadByteCount += payloadByteCount
      lifetime.characterCount += characterCount
      lifetime.firstEventAt = minDate(lifetime.firstEventAt, input.occurredAt)
      lifetime.lastEventAt = maxDate(lifetime.lastEventAt, input.occurredAt)
      metadata.exactTrackingStartedAt = minDate(
        metadata.exactTrackingStartedAt,
        input.occurredAt
      )

      try modelContext.save()
    }

    // Pruning is opportunistic and cannot turn a successfully recorded event
    // into a failed record operation.
    try? pruneRawEventsIfNeeded(now: input.occurredAt)
    return true
  }

  func snapshot(
    period: InsightsPeriod,
    now: Date,
    timeZone: TimeZone
  ) throws -> InsightsSnapshot {
    let today = AnalyticsDay.ordinal(containing: now, timeZone: timeZone)
    let allDaily = try modelContext.fetch(FetchDescriptor<AnalyticsDailyAggregate>())

    let window: (start: Int, previousStart: Int?, previousEnd: Int?)
    switch period {
    case .sevenDays:
      window = (today - 6, today - 13, today - 7)
    case .thirtyDays:
      window = (today - 29, today - 59, today - 30)
    case .oneYear:
      window = (today - 364, today - 729, today - 365)
    case .all:
      window = (min(allDaily.map(\.dayOrdinal).min() ?? today, today), nil, nil)
    }

    let currentDaily = allDaily.filter {
      $0.dayOrdinal >= window.start && $0.dayOrdinal <= today
    }
    let dailyByOrdinal = Dictionary(uniqueKeysWithValues: currentDaily.map {
      ($0.dayOrdinal, $0)
    })
    let dailyActivity = (window.start...today).map { ordinal in
      let aggregate = dailyByOrdinal[ordinal]
      return InsightsActivityPoint(
        date: AnalyticsDay.date(for: ordinal, timeZone: timeZone),
        captured: aggregate?.captured ?? 0,
        recalled: aggregate?.recalled ?? 0
      )
    }
    let captured = currentDaily.reduce(0) { $0 + $1.captured }
    let recalled = currentDaily.reduce(0) { $0 + $1.recalled }
    let activeDays = currentDaily.count { $0.captured > 0 }

    let previousPeriodChange: Double?
    if let previousStart = window.previousStart, let previousEnd = window.previousEnd {
      // Today is still partial. Compare only completed current days against
      // the same number of most-recent completed days in the prior window.
      let comparableCaptured = currentDaily
        .filter { $0.dayOrdinal < today }
        .reduce(0) { $0 + $1.captured }
      let previousCaptured = allDaily
        .filter { $0.dayOrdinal > previousStart && $0.dayOrdinal <= previousEnd }
        .reduce(0) { $0 + $1.captured }
      previousPeriodChange = previousCaptured > 0
        ? Double(comparableCaptured - previousCaptured) / Double(previousCaptured)
        : nil
    } else {
      previousPeriodChange = nil
    }

    let applicationRows = try applicationAggregates(
      from: window.start,
      through: today
    )
    var applications: [String: Int] = [:]
    for row in applicationRows {
      applications[row.bundleIdentifier, default: 0] += row.captured
    }
    let topApplications = applications
      .filter { $0.value > 0 }
      .map { InsightsApplicationMetric(bundleIdentifier: $0.key, count: $0.value) }
      .sorted {
        if $0.count == $1.count { return $0.bundleIdentifier < $1.bundleIdentifier }
        return $0.count > $1.count
      }
      .prefix(8)

    let contentRows = try contentAggregates(from: window.start, through: today)
    var contentCounts: [AnalyticsContentCategory: Int] = [:]
    for row in contentRows {
      guard let category = AnalyticsContentCategory(rawValue: row.categoryRawValue) else { continue }
      contentCounts[category, default: 0] += row.captured
    }
    let contentComposition = AnalyticsContentCategory.allCases.map {
      InsightsContentMetric(category: $0, count: contentCounts[$0, default: 0])
    }

    let busiestDay = dailyActivity
      .filter { $0.captured > 0 }
      .max {
        if $0.captured == $1.captured { return $0.date < $1.date }
        return $0.captured < $1.captured
      }
    let activity = bucketedActivity(
      dailyActivity,
      period: period,
      timeZone: timeZone
    )

    let metadata = try existingMetadata()
    let legacy = try existingLegacySnapshot().map {
      InsightsLegacySummary(
        retainedClips: $0.retainedClips,
        representedCaptures: $0.representedCaptures
      )
    }

    return InsightsSnapshot(
      period: period,
      captured: captured,
      recalled: recalled,
      activeDays: activeDays,
      currentStreak: currentStreak(allDaily: allDaily, today: today),
      previousPeriodChange: previousPeriodChange,
      activity: activity,
      topApplications: Array(topApplications),
      contentComposition: contentComposition,
      busiestDay: busiestDay,
      exactTrackingStartedAt: metadata?.exactTrackingStartedAt,
      legacySummary: legacy
    )
  }

  func setLegacySnapshot(
    retainedClips: Int,
    representedCaptures: Int,
    capturedAt: Date
  ) throws {
    try modelContext.transaction {
      if let snapshot = try existingLegacySnapshot() {
        snapshot.capturedAt = capturedAt
        snapshot.retainedClips = max(0, retainedClips)
        snapshot.representedCaptures = max(0, representedCaptures)
      } else {
        modelContext.insert(AnalyticsLegacySnapshot(
          capturedAt: capturedAt,
          retainedClips: retainedClips,
          representedCaptures: representedCaptures
        ))
      }
      try modelContext.save()
    }
  }

  func deleteRawEvents(for stableIDs: Set<UUID>, deletedAt: Date) throws {
    guard !stableIDs.isEmpty else { return }
    for stableID in stableIDs {
      deletedAtByStableID[stableID] = max(
        deletedAtByStableID[stableID] ?? .distantPast,
        deletedAt
      )
    }
    let events = try modelContext.fetch(FetchDescriptor<AnalyticsRawEvent>())
    for event in events where event.stableClipID.map(stableIDs.contains) == true {
      modelContext.delete(event)
    }
    let affinity = try modelContext.fetch(FetchDescriptor<AnalyticsClipAffinityAggregate>())
    for row in affinity where stableIDs.contains(row.stableClipID) {
      modelContext.delete(row)
    }
    try modelContext.save()
  }

  func deleteAllRawEvents(clearedAt: Date) throws {
    lastRawClearAt = max(lastRawClearAt ?? .distantPast, clearedAt)
    deletedAtByStableID.removeAll()
    try modelContext.delete(model: AnalyticsRawEvent.self)
    try modelContext.delete(model: AnalyticsClipAffinityAggregate.self)
    try modelContext.save()
  }

  func pruneRawEvents(now: Date) throws {
    let cutoff = now.addingTimeInterval(-TimeInterval(Self.rawRetentionDays * 86_400))
    try modelContext.delete(
      model: AnalyticsRawEvent.self,
      where: #Predicate { $0.occurredAt < cutoff }
    )
    let receiptCutoff = now.addingTimeInterval(
      -TimeInterval(Self.receiptRetentionDays * 86_400)
    )
    try modelContext.delete(
      model: AnalyticsEventReceipt.self,
      where: #Predicate { $0.occurredAt < receiptCutoff }
    )
    let metadata = try metadata()
    metadata.lastRawEventPrunedAt = now
    try modelContext.save()
  }

  func resetAll(resetAt: Date) throws {
    lastResetAt = max(lastResetAt ?? .distantPast, resetAt)
    lastRawClearAt = nil
    deletedAtByStableID.removeAll()
    try modelContext.transaction {
      try modelContext.delete(model: AnalyticsRawEvent.self)
      try modelContext.delete(model: AnalyticsEventReceipt.self)
      try modelContext.delete(model: AnalyticsDailyAggregate.self)
      try modelContext.delete(model: AnalyticsApplicationAggregate.self)
      try modelContext.delete(model: AnalyticsContentAggregate.self)
      try modelContext.delete(model: AnalyticsFlowAggregate.self)
      try modelContext.delete(model: AnalyticsClipAffinityAggregate.self)
      try modelContext.delete(model: AnalyticsLifetimeAggregate.self)
      try modelContext.delete(model: AnalyticsMetadata.self)
      try modelContext.delete(model: AnalyticsLegacySnapshot.self)
      try modelContext.save()
    }
  }

  func affinity(
    for stableIDs: [UUID],
    destinationBundleID: String?
  ) throws -> [UUID: Double] {
    guard !stableIDs.isEmpty else { return [:] }
    let requested = Set(stableIDs)
    let destinationBundleID = normalizedBundleID(destinationBundleID)
    let rows = try modelContext.fetch(FetchDescriptor<AnalyticsClipAffinityAggregate>())
      .filter { requested.contains($0.stableClipID) }

    var overall: [UUID: Int] = [:]
    var contextual: [UUID: Int] = [:]
    for row in rows {
      if row.destinationBundleID == nil {
        overall[row.stableClipID, default: 0] += row.recallCount
      } else if row.destinationBundleID == destinationBundleID {
        contextual[row.stableClipID, default: 0] += row.recallCount
      }
    }

    var scores: [UUID: Double] = [:]
    for stableID in stableIDs {
      let total = overall[stableID, default: 0]
      let inDestination = contextual[stableID, default: 0]
      guard total + inDestination > 0 else { continue }
      // Contextual recalls count twice. The saturating curve prevents a very
      // frequently used clip from overwhelming semantic relevance forever.
      let evidence = Double(total + (2 * inDestination))
      scores[stableID] = 1 - exp(-0.35 * evidence)
    }
    return scores
  }

  func sourceDestinationAffinity(
    sourceBundleIDs: [String],
    destinationBundleID: String?
  ) throws -> [String: Double] {
    let sources = Set(sourceBundleIDs.compactMap(normalizedBundleID))
    guard !sources.isEmpty,
          let destination = normalizedBundleID(destinationBundleID) else { return [:] }
    let rows = try modelContext.fetch(FetchDescriptor<AnalyticsFlowAggregate>(
      predicate: #Predicate { $0.destinationBundleID == destination }
    ))
    var counts: [String: Int] = [:]
    for row in rows where sources.contains(row.sourceBundleID)
      && row.destinationBundleID == destination {
      counts[row.sourceBundleID, default: 0] += row.count
    }
    return counts.mapValues { count in
      // This is a deliberately small cold-start prior. It saturates quickly,
      // and the ranker caps its total influence at three percentage points.
      1 - exp(-0.25 * Double(count))
    }
  }

  func rawEventCount() throws -> Int {
    try modelContext.fetchCount(FetchDescriptor<AnalyticsRawEvent>())
  }

  private func pruneRawEventsIfNeeded(now: Date) throws {
    let metadata = try metadata()
    if let lastPrunedAt = metadata.lastRawEventPrunedAt,
       now.timeIntervalSince(lastPrunedAt) < 86_400 {
      return
    }
    try pruneRawEvents(now: now)
  }

  private func dailyAggregate(dayOrdinal: Int) throws -> AnalyticsDailyAggregate {
    let key = String(dayOrdinal)
    var descriptor = FetchDescriptor<AnalyticsDailyAggregate>(
      predicate: #Predicate { $0.key == key }
    )
    descriptor.fetchLimit = 1
    if let aggregate = try modelContext.fetch(descriptor).first { return aggregate }
    let aggregate = AnalyticsDailyAggregate(dayOrdinal: dayOrdinal)
    modelContext.insert(aggregate)
    return aggregate
  }

  private func applicationAggregate(
    dayOrdinal: Int,
    bundleIdentifier: String
  ) throws -> AnalyticsApplicationAggregate {
    let key = "\(dayOrdinal)|\(bundleIdentifier)"
    var descriptor = FetchDescriptor<AnalyticsApplicationAggregate>(
      predicate: #Predicate { $0.key == key }
    )
    descriptor.fetchLimit = 1
    if let aggregate = try modelContext.fetch(descriptor).first { return aggregate }
    let aggregate = AnalyticsApplicationAggregate(
      dayOrdinal: dayOrdinal,
      bundleIdentifier: bundleIdentifier
    )
    modelContext.insert(aggregate)
    return aggregate
  }

  private func contentAggregate(
    dayOrdinal: Int,
    category: AnalyticsContentCategory
  ) throws -> AnalyticsContentAggregate {
    let key = "\(dayOrdinal)|\(category.rawValue)"
    var descriptor = FetchDescriptor<AnalyticsContentAggregate>(
      predicate: #Predicate { $0.key == key }
    )
    descriptor.fetchLimit = 1
    if let aggregate = try modelContext.fetch(descriptor).first { return aggregate }
    let aggregate = AnalyticsContentAggregate(dayOrdinal: dayOrdinal, category: category)
    modelContext.insert(aggregate)
    return aggregate
  }

  private func flowAggregate(
    dayOrdinal: Int,
    sourceBundleID: String,
    destinationBundleID: String
  ) throws -> AnalyticsFlowAggregate {
    let key = "\(dayOrdinal)|\(sourceBundleID)|\(destinationBundleID)"
    var descriptor = FetchDescriptor<AnalyticsFlowAggregate>(
      predicate: #Predicate { $0.key == key }
    )
    descriptor.fetchLimit = 1
    if let aggregate = try modelContext.fetch(descriptor).first { return aggregate }
    let aggregate = AnalyticsFlowAggregate(
      dayOrdinal: dayOrdinal,
      sourceBundleID: sourceBundleID,
      destinationBundleID: destinationBundleID
    )
    modelContext.insert(aggregate)
    return aggregate
  }

  private func incrementAffinity(
    stableClipID: UUID,
    destinationBundleID: String?,
    occurredAt: Date
  ) throws {
    let destinationKey = destinationBundleID ?? "*"
    let key = "\(stableClipID.uuidString)|\(destinationKey)"
    var descriptor = FetchDescriptor<AnalyticsClipAffinityAggregate>(
      predicate: #Predicate { $0.key == key }
    )
    descriptor.fetchLimit = 1
    let aggregate: AnalyticsClipAffinityAggregate
    if let existing = try modelContext.fetch(descriptor).first {
      aggregate = existing
    } else {
      aggregate = AnalyticsClipAffinityAggregate(
        stableClipID: stableClipID,
        destinationBundleID: destinationBundleID,
        recalledAt: occurredAt
      )
      modelContext.insert(aggregate)
    }
    aggregate.recallCount += 1
    aggregate.lastRecalledAt = max(aggregate.lastRecalledAt, occurredAt)
  }

  private func lifetimeAggregate() throws -> AnalyticsLifetimeAggregate {
    let key = "lifetime"
    var descriptor = FetchDescriptor<AnalyticsLifetimeAggregate>(
      predicate: #Predicate { $0.key == key }
    )
    descriptor.fetchLimit = 1
    if let aggregate = try modelContext.fetch(descriptor).first { return aggregate }
    let aggregate = AnalyticsLifetimeAggregate()
    modelContext.insert(aggregate)
    return aggregate
  }

  private func metadata() throws -> AnalyticsMetadata {
    if let metadata = try existingMetadata() { return metadata }
    let metadata = AnalyticsMetadata()
    modelContext.insert(metadata)
    return metadata
  }

  private func existingMetadata() throws -> AnalyticsMetadata? {
    let key = "metadata"
    var descriptor = FetchDescriptor<AnalyticsMetadata>(
      predicate: #Predicate { $0.key == key }
    )
    descriptor.fetchLimit = 1
    return try modelContext.fetch(descriptor).first
  }

  private func existingLegacySnapshot() throws -> AnalyticsLegacySnapshot? {
    let key = "legacy"
    var descriptor = FetchDescriptor<AnalyticsLegacySnapshot>(
      predicate: #Predicate { $0.key == key }
    )
    descriptor.fetchLimit = 1
    return try modelContext.fetch(descriptor).first
  }

  private func applicationAggregates(
    from start: Int,
    through end: Int
  ) throws -> [AnalyticsApplicationAggregate] {
    let descriptor = FetchDescriptor<AnalyticsApplicationAggregate>(
      predicate: #Predicate { $0.dayOrdinal >= start && $0.dayOrdinal <= end }
    )
    return try modelContext.fetch(descriptor)
  }

  private func contentAggregates(
    from start: Int,
    through end: Int
  ) throws -> [AnalyticsContentAggregate] {
    let descriptor = FetchDescriptor<AnalyticsContentAggregate>(
      predicate: #Predicate { $0.dayOrdinal >= start && $0.dayOrdinal <= end }
    )
    return try modelContext.fetch(descriptor)
  }

  private func currentStreak(
    allDaily: [AnalyticsDailyAggregate],
    today: Int
  ) -> Int {
    let active = Set(allDaily.lazy
      .filter { $0.captured > 0 && $0.dayOrdinal <= today }
      .map(\.dayOrdinal))
    var cursor = active.contains(today) ? today : today - 1
    var streak = 0
    while active.contains(cursor) {
      streak += 1
      cursor -= 1
    }
    return streak
  }

  private func bucketedActivity(
    _ activity: [InsightsActivityPoint],
    period: InsightsPeriod,
    timeZone: TimeZone
  ) -> [InsightsActivityPoint] {
    let component: Calendar.Component
    switch period {
    case .sevenDays, .thirtyDays:
      return activity
    case .oneYear:
      component = .weekOfYear
    case .all:
      component = .month
    }

    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    var grouped: [Date: (captured: Int, recalled: Int)] = [:]
    for point in activity {
      guard let start = calendar.dateInterval(of: component, for: point.date)?.start else {
        continue
      }
      grouped[start, default: (0, 0)].captured += point.captured
      grouped[start, default: (0, 0)].recalled += point.recalled
    }
    return grouped.map {
      InsightsActivityPoint(date: $0.key, captured: $0.value.captured, recalled: $0.value.recalled)
    }
    .sorted { $0.date < $1.date }
  }

  private func normalizedBundleID(_ value: String?) -> String? {
    guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
          !value.isEmpty else { return nil }
    return value
  }

  private func minDate(_ lhs: Date?, _ rhs: Date) -> Date {
    guard let lhs else { return rhs }
    return min(lhs, rhs)
  }

  private func maxDate(_ lhs: Date?, _ rhs: Date) -> Date {
    guard let lhs else { return rhs }
    return max(lhs, rhs)
  }
}

@MainActor
final class Analytics {
  static let shared = Analytics()

  var isEnabled: Bool
  private(set) var lastError: Error?

  private let store: AnalyticsStore?

  private init() {
    #if DEBUG
    let inMemory = CommandLine.arguments.contains("enable-testing")
    #else
    let inMemory = false
    #endif
    do {
      let container = try Self.makeContainer(inMemory: inMemory)
      store = AnalyticsStore(modelContainer: container)
      isEnabled = true
      lastError = nil
    } catch {
      store = nil
      isEnabled = false
      lastError = error
    }
  }

  init(inMemory: Bool) throws {
    let container = try Self.makeContainer(inMemory: inMemory)
    store = AnalyticsStore(modelContainer: container)
    isEnabled = true
    lastError = nil
  }

  @discardableResult
  func record(_ input: AnalyticsEventInput) async -> Bool {
    guard isEnabled, let store else { return false }
    do {
      let recorded = try await store.record(input)
      lastError = nil
      if recorded {
        NotificationCenter.default.post(
          name: Notification.Name("ClippedAnalyticsDidChange"),
          object: nil
        )
      }
      return recorded
    } catch {
      lastError = error
      return false
    }
  }

  func snapshot(period: InsightsPeriod) async -> InsightsSnapshot {
    await snapshot(period: period, now: .now, timeZone: .current)
  }

  func snapshot(
    period: InsightsPeriod,
    now: Date,
    timeZone: TimeZone
  ) async -> InsightsSnapshot {
    guard isEnabled, let store else { return .empty(period: period) }
    do {
      let snapshot = try await store.snapshot(period: period, now: now, timeZone: timeZone)
      lastError = nil
      return snapshot
    } catch {
      lastError = error
      return .empty(period: period)
    }
  }

  func setLegacySnapshot(
    retainedClips: Int,
    representedCaptures: Int,
    capturedAt: Date = .now
  ) async -> Bool {
    guard isEnabled, let store else { return false }
    do {
      try await store.setLegacySnapshot(
        retainedClips: retainedClips,
        representedCaptures: representedCaptures,
        capturedAt: capturedAt
      )
      NotificationCenter.default.post(
        name: Notification.Name("ClippedAnalyticsDidChange"),
        object: nil
      )
      lastError = nil
      return true
    } catch {
      lastError = error
      return false
    }
  }

  func deleteRawEvents(for stableIDs: Set<UUID>) async {
    guard let store else { return }
    do {
      try await store.deleteRawEvents(for: stableIDs, deletedAt: .now)
    } catch {
      lastError = error
    }
  }

  func deleteAllRawEvents() async {
    guard let store else { return }
    do {
      try await store.deleteAllRawEvents(clearedAt: .now)
    } catch {
      lastError = error
    }
  }

  func pruneRawEvents(now: Date = .now) async {
    guard let store else { return }
    do {
      try await store.pruneRawEvents(now: now)
    } catch {
      lastError = error
    }
  }

  func resetAll() async {
    guard let store else { return }
    do {
      try await store.resetAll(resetAt: .now)
      lastError = nil
      NotificationCenter.default.post(
        name: Notification.Name("ClippedAnalyticsDidChange"),
        object: nil
      )
    } catch {
      lastError = error
    }
  }

  func affinity(
    for stableIDs: [UUID],
    destinationBundleID: String?
  ) async -> [UUID: Double] {
    guard isEnabled, let store else { return [:] }
    do {
      return try await store.affinity(
        for: stableIDs,
        destinationBundleID: destinationBundleID
      )
    } catch {
      lastError = error
      return [:]
    }
  }

  func sourceDestinationAffinity(
    sourceBundleIDs: [String],
    destinationBundleID: String?
  ) async -> [String: Double] {
    guard isEnabled, let store else { return [:] }
    do {
      return try await store.sourceDestinationAffinity(
        sourceBundleIDs: sourceBundleIDs,
        destinationBundleID: destinationBundleID
      )
    } catch {
      lastError = error
      return [:]
    }
  }

  func rawEventCount() async -> Int {
    guard let store else { return 0 }
    do {
      return try await store.rawEventCount()
    } catch {
      lastError = error
      return 0
    }
  }

  private static func makeContainer(inMemory: Bool) throws -> ModelContainer {
    let schema = Schema([
      AnalyticsRawEvent.self,
      AnalyticsEventReceipt.self,
      AnalyticsDailyAggregate.self,
      AnalyticsApplicationAggregate.self,
      AnalyticsContentAggregate.self,
      AnalyticsFlowAggregate.self,
      AnalyticsClipAffinityAggregate.self,
      AnalyticsLifetimeAggregate.self,
      AnalyticsMetadata.self,
      AnalyticsLegacySnapshot.self
    ])

    let configuration: ModelConfiguration
    if inMemory {
      configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
    } else {
      let directory = URL.applicationSupportDirectory.appending(path: "Clipped")
      try FileManager.default.createDirectory(
        at: directory,
        withIntermediateDirectories: true
      )
      configuration = ModelConfiguration(
        schema: schema,
        url: directory.appending(path: "Analytics.sqlite")
      )
    }
    return try ModelContainer(for: schema, configurations: configuration)
  }
}
