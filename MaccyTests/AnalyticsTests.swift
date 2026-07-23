import XCTest
@testable import Clipped

@MainActor
final class AnalyticsTests: XCTestCase {
  private let utc = TimeZone(secondsFromGMT: 0)!

  func testRecordIsIdempotentAndKeepsContextualAffinity() async throws {
    let analytics = try Analytics(inMemory: true)
    let stableID = UUID()
    let occurredAt = date(2026, 7, 20)
    let input = event(
      key: "recall-1",
      at: occurredAt,
      kind: .recallPaste,
      stableID: stableID,
      source: "org.mozilla.firefox",
      destination: "com.apple.Notes",
      category: .text
    )

    let firstRecord = await analytics.record(input)
    let duplicateRecord = await analytics.record(input)
    XCTAssertTrue(firstRecord)
    XCTAssertFalse(duplicateRecord)

    let snapshot = await analytics.snapshot(
      period: .sevenDays,
      now: occurredAt,
      timeZone: utc
    )
    XCTAssertEqual(snapshot.captured, 0)
    XCTAssertEqual(snapshot.recalled, 1)
    let rawEventCount = await analytics.rawEventCount()
    XCTAssertEqual(rawEventCount, 1)

    let affinities = await analytics.affinity(
      for: [stableID],
      destinationBundleID: "com.apple.Notes"
    )
    let otherDestination = await analytics.affinity(
      for: [stableID],
      destinationBundleID: "com.apple.TextEdit"
    )
    XCTAssertGreaterThan(affinities[stableID] ?? 0, otherDestination[stableID] ?? 0)
    let sourceAffinity = await analytics.sourceDestinationAffinity(
      sourceBundleIDs: ["org.mozilla.firefox"],
      destinationBundleID: "com.apple.Notes"
    )
    XCTAssertGreaterThan(sourceAffinity["org.mozilla.firefox"] ?? 0, 0)
  }

  func testSnapshotAggregatesPeriodsAppsContentAndStreak() async throws {
    let analytics = try Analytics(inMemory: true)
    let now = date(2026, 1, 10)

    // Previous seven-day window.
    let previousRecorded = await analytics.record(event(
      key: "previous",
      at: date(2026, 1, 3),
      source: "com.previous.App",
      category: .other
    ))
    XCTAssertTrue(previousRecorded)

    let yesterdayRecorded = await analytics.record(event(
      key: "yesterday",
      at: date(2026, 1, 9),
      source: "com.example.Editor",
      category: .image
    ))
    XCTAssertTrue(yesterdayRecorded)
    let todayCaptureRecorded = await analytics.record(event(
      key: "today-capture",
      at: now,
      source: "com.example.Editor",
      category: .text
    ))
    XCTAssertTrue(todayCaptureRecorded)
    let todayRecallRecorded = await analytics.record(event(
      key: "today-recall",
      at: now.addingTimeInterval(60),
      kind: .recallPastePlain,
      stableID: UUID(),
      source: "com.example.Editor",
      destination: "com.example.Terminal",
      category: .text
    ))
    XCTAssertTrue(todayRecallRecorded)

    let snapshot = await analytics.snapshot(
      period: .sevenDays,
      now: now,
      timeZone: utc
    )

    XCTAssertEqual(snapshot.captured, 2)
    XCTAssertEqual(snapshot.recalled, 1)
    XCTAssertEqual(snapshot.activeDays, 2)
    XCTAssertEqual(snapshot.currentStreak, 2)
    XCTAssertEqual(snapshot.activity.count, 7)
    XCTAssertEqual(snapshot.busiestDay?.captured, 1)
    XCTAssertEqual(snapshot.busiestDay?.recalled, 1)
    XCTAssertEqual(snapshot.exactTrackingStartedAt, date(2026, 1, 3))

    let change = try XCTUnwrap(snapshot.previousPeriodChange)
    XCTAssertEqual(change, 0, accuracy: 0.0001)

    XCTAssertEqual(snapshot.topApplications.first?.bundleIdentifier, "com.example.Editor")
    XCTAssertEqual(snapshot.topApplications.first?.count, 2)
    XCTAssertEqual(
      snapshot.contentComposition.first(where: { $0.category == .text })?.count,
      1
    )
    XCTAssertEqual(
      snapshot.contentComposition.first(where: { $0.category == .image })?.count,
      1
    )
  }

  func testLocalDayUsesEventTimezoneRatherThanUTCDay() async throws {
    let analytics = try Analytics(inMemory: true)
    let chicago = try XCTUnwrap(TimeZone(identifier: "America/Chicago"))
    // This instant is July 10 UTC but still July 9 in Chicago.
    let occurredAt = date(2026, 7, 10, hour: 1)
    let recorded = await analytics.record(event(
      key: "timezone",
      at: occurredAt,
      source: "org.mozilla.firefox",
      category: .text,
      timeZone: chicago
    ))
    XCTAssertTrue(recorded)

    let snapshot = await analytics.snapshot(
      period: .sevenDays,
      now: date(2026, 7, 10, hour: 12),
      timeZone: chicago
    )
    let activePoint = try XCTUnwrap(snapshot.activity.first(where: { $0.captured == 1 }))
    XCTAssertEqual(activePoint.date, date(2026, 7, 9, hour: 5))
  }

  func testDeletingRawEventsPreservesAggregatesButRemovesClipAffinity() async throws {
    let analytics = try Analytics(inMemory: true)
    let stableID = UUID()
    let now = date(2026, 7, 20)

    let captureRecorded = await analytics.record(event(
      key: "capture",
      at: now,
      stableID: stableID,
      source: "org.mozilla.firefox",
      category: .text
    ))
    XCTAssertTrue(captureRecorded)
    let recallRecorded = await analytics.record(event(
      key: "recall",
      at: now.addingTimeInterval(60),
      kind: .recallPaste,
      stableID: stableID,
      source: "org.mozilla.firefox",
      destination: "com.apple.Notes",
      category: .text
    ))
    XCTAssertTrue(recallRecorded)

    await analytics.deleteRawEvents(for: [stableID])
    let rawEventCount = await analytics.rawEventCount()
    XCTAssertEqual(rawEventCount, 0)

    let snapshot = await analytics.snapshot(
      period: .all,
      now: now,
      timeZone: utc
    )
    XCTAssertEqual(snapshot.captured, 1)
    XCTAssertEqual(snapshot.recalled, 1)
    let affinities = await analytics.affinity(
      for: [stableID],
      destinationBundleID: "com.apple.Notes"
    )
    XCTAssertNil(affinities[stableID])

    // The permanent receipt still prevents a cleared raw event from being
    // counted again if its producer retries.
    let retriedRecord = await analytics.record(event(
      key: "capture",
      at: now,
      stableID: stableID,
      source: "org.mozilla.firefox",
      category: .text
    ))
    XCTAssertFalse(retriedRecord)
  }

  func testPruningKeepsLifetimeAggregates() async throws {
    let analytics = try Analytics(inMemory: true)
    let old = date(2025, 1, 1)
    let now = date(2026, 1, 1)

    let oldRecorded = await analytics.record(event(key: "old", at: old))
    let newRecorded = await analytics.record(event(key: "new", at: now))
    XCTAssertTrue(oldRecorded)
    XCTAssertTrue(newRecorded)
    await analytics.pruneRawEvents(now: now)

    let rawEventCount = await analytics.rawEventCount()
    XCTAssertEqual(rawEventCount, 1)
    let snapshot = await analytics.snapshot(period: .all, now: now, timeZone: utc)
    XCTAssertEqual(snapshot.captured, 2)
  }

  func testResetRemovesEventsAggregatesMetadataAndLegacySnapshot() async throws {
    let analytics = try Analytics(inMemory: true)
    let stableID = UUID()
    let now = date(2026, 7, 20)
    let input = event(
      key: "resettable",
      at: now,
      kind: .recallCopy,
      stableID: stableID,
      destination: "com.apple.Notes"
    )
    let recorded = await analytics.record(input)
    XCTAssertTrue(recorded)
    _ = await analytics.setLegacySnapshot(
      retainedClips: 309,
      representedCaptures: 811,
      capturedAt: now
    )

    await analytics.resetAll()

    let snapshot = await analytics.snapshot(period: .all, now: now, timeZone: utc)
    XCTAssertEqual(snapshot.captured, 0)
    XCTAssertEqual(snapshot.recalled, 0)
    XCTAssertNil(snapshot.exactTrackingStartedAt)
    XCTAssertNil(snapshot.legacySummary)
    let rawEventCount = await analytics.rawEventCount()
    XCTAssertEqual(rawEventCount, 0)
    let affinities = await analytics.affinity(
      for: [stableID],
      destinationBundleID: "com.apple.Notes"
    )
    XCTAssertTrue(affinities.isEmpty)

    // Reset also removes idempotency receipts, enabling an intentional fresh start.
    let freshInput = event(
      key: "resettable",
      at: now,
      kind: .recallCopy,
      stableID: stableID,
      destination: "com.apple.Notes"
    )
    let recordedAfterReset = await analytics.record(freshInput)
    XCTAssertTrue(recordedAfterReset)
  }

  func testLongPeriodsUseBoundedChartBuckets() async throws {
    let analytics = try Analytics(inMemory: true)
    let start = date(2024, 1, 15)
    let end = date(2026, 7, 20)
    let startRecorded = await analytics.record(event(key: "bucket-start", at: start))
    let endRecorded = await analytics.record(event(key: "bucket-end", at: end))
    XCTAssertTrue(startRecorded)
    XCTAssertTrue(endRecorded)

    let year = await analytics.snapshot(period: .oneYear, now: end, timeZone: utc)
    XCTAssertLessThanOrEqual(year.activity.count, 54)
    XCTAssertEqual(year.activity.reduce(0) { $0 + $1.captured }, 1)

    let all = await analytics.snapshot(period: .all, now: end, timeZone: utc)
    XCTAssertLessThanOrEqual(all.activity.count, 31)
    XCTAssertEqual(all.activity.reduce(0) { $0 + $1.captured }, 2)
  }

  func testResetRejectsRecordWorkEnqueuedBeforeReset() async throws {
    let analytics = try Analytics(inMemory: true)
    await analytics.resetAll()

    let stale = event(
      key: "stale-after-reset",
      at: date(2026, 7, 20),
      enqueuedAt: .distantPast
    )
    let recorded = await analytics.record(stale)
    XCTAssertFalse(recorded)
    let rawCount = await analytics.rawEventCount()
    XCTAssertEqual(rawCount, 0)
  }

  func testDeleteRejectsOlderPendingRecordForSameClip() async throws {
    let analytics = try Analytics(inMemory: true)
    let stableID = UUID()
    await analytics.deleteRawEvents(for: [stableID])

    let stale = event(
      key: "stale-after-delete",
      at: date(2026, 7, 20),
      stableID: stableID,
      enqueuedAt: .distantPast
    )
    let recorded = await analytics.record(stale)
    XCTAssertFalse(recorded)
    let rawCount = await analytics.rawEventCount()
    XCTAssertEqual(rawCount, 0)
  }

  private func event(
    key: String,
    at occurredAt: Date,
    kind: AnalyticsEventKind = .capture,
    stableID: UUID? = nil,
    source: String? = "com.example.Source",
    destination: String? = nil,
    category: AnalyticsContentCategory = .text,
    timeZone: TimeZone? = nil,
    enqueuedAt: Date = .now
  ) -> AnalyticsEventInput {
    let timeZone = timeZone ?? utc
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    return AnalyticsEventInput(
      idempotencyKey: key,
      occurredAt: occurredAt,
      localDay: calendar.startOfDay(for: occurredAt),
      timezoneIdentifier: timeZone.identifier,
      kind: kind,
      stableClipID: stableID,
      sourceBundleID: source,
      destinationBundleID: destination,
      contentCategory: category,
      payloadByteCount: 128,
      characterCount: category == .text ? 32 : 0,
      sessionID: nil,
      attributionConfidence: 1,
      enqueuedAt: enqueuedAt
    )
  }

  private func date(
    _ year: Int,
    _ month: Int,
    _ day: Int,
    hour: Int = 12
  ) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = utc
    return calendar.date(from: DateComponents(
      year: year,
      month: month,
      day: day,
      hour: hour
    ))!
  }
}
