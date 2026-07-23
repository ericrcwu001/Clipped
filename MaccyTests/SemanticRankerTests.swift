import Foundation
import SwiftData
import XCTest
@testable import Clipped

@MainActor
final class SemanticRankerTests: XCTestCase {
  func testExactEqualityAlwaysWins() {
    let exact = SemanticRanker.score(SemanticRankingFeatures(
      semantic: 0,
      lexical: 0,
      recency: 0,
      destinationAffinity: 0,
      sourceDestinationAffinity: 0,
      frequency: 0,
      literalMatch: false,
      exactEquality: true
    ))
    let strongestNonExact = SemanticRanker.score(SemanticRankingFeatures(
      semantic: 1,
      lexical: 1,
      recency: 1,
      destinationAffinity: 1,
      sourceDestinationAffinity: 1,
      frequency: 1,
      literalMatch: false,
      exactEquality: false
    ))

    XCTAssertEqual(exact, 3)
    XCTAssertEqual(strongestNonExact, 1, accuracy: 0.0001)
    XCTAssertGreaterThan(exact, strongestNonExact)
  }

  func testContextCannotOverwhelmContentRelevance() {
    let contextualOnly = SemanticRanker.score(SemanticRankingFeatures(
      semantic: 0,
      lexical: 0,
      recency: 0,
      destinationAffinity: 1,
      sourceDestinationAffinity: 0,
      frequency: 1,
      literalMatch: false,
      exactEquality: false
    ))
    let relevant = SemanticRanker.score(SemanticRankingFeatures(
      semantic: 0.8,
      lexical: 0.5,
      recency: 0,
      destinationAffinity: 0,
      sourceDestinationAffinity: 0,
      frequency: 0,
      literalMatch: true,
      exactEquality: false
    ))

    XCTAssertEqual(contextualOnly, 0.07, accuracy: 0.0001)
    XCTAssertGreaterThan(relevant, contextualOnly)
  }

  func testLiteralMatchOutranksStrongestNonLiteralCandidate() {
    let literal = SemanticRanker.score(SemanticRankingFeatures(
      semantic: 0,
      lexical: 0,
      recency: 0,
      destinationAffinity: 0,
      sourceDestinationAffinity: 0,
      frequency: 0,
      literalMatch: true,
      exactEquality: false
    ))
    let strongestNonLiteral = SemanticRanker.score(SemanticRankingFeatures(
      semantic: 1,
      lexical: 1,
      recency: 1,
      destinationAffinity: 1,
      sourceDestinationAffinity: 1,
      frequency: 1,
      literalMatch: false,
      exactEquality: false
    ))

    XCTAssertGreaterThan(literal, strongestNonLiteral)
  }

  func testFeaturesAreClamped() {
    let score = SemanticRanker.score(SemanticRankingFeatures(
      semantic: 10,
      lexical: -4,
      recency: 5,
      destinationAffinity: 2,
      sourceDestinationAffinity: 8,
      frequency: 7,
      literalMatch: false,
      exactEquality: false
    ))

    XCTAssertEqual(score, 0.70, accuracy: 0.0001)
  }

  func testSourceDestinationPriorIsStrictlyCapped() {
    let withoutPrior = SemanticRanker.score(SemanticRankingFeatures(
      semantic: 0.6,
      lexical: 0.2,
      recency: 0,
      destinationAffinity: 0,
      sourceDestinationAffinity: 0,
      frequency: 0,
      literalMatch: false,
      exactEquality: false
    ))
    let withPrior = SemanticRanker.score(SemanticRankingFeatures(
      semantic: 0.6,
      lexical: 0.2,
      recency: 0,
      destinationAffinity: 0,
      sourceDestinationAffinity: 1,
      frequency: 0,
      literalMatch: false,
      exactEquality: false
    ))

    XCTAssertEqual(withPrior - withoutPrior, 0.03, accuracy: 0.0001)
  }

  func testResetAndDeleteTimestampsRejectStaleIndexWork() {
    let now = Date()
    XCTAssertFalse(SemanticIndexLifecyclePolicy.accepts(
      enqueuedAt: now.addingTimeInterval(-1),
      lastResetAt: now,
      deletedAt: nil
    ))
    XCTAssertFalse(SemanticIndexLifecyclePolicy.accepts(
      enqueuedAt: now.addingTimeInterval(-1),
      lastResetAt: nil,
      deletedAt: now
    ))
    XCTAssertTrue(SemanticIndexLifecyclePolicy.accepts(
      enqueuedAt: now.addingTimeInterval(1),
      lastResetAt: now,
      deletedAt: now
    ))
  }

  func testGenerationMismatchRequiresRebuild() {
    XCTAssertTrue(SemanticIndexLifecyclePolicy.generationMatches(
      storedSchemaVersion: 1,
      storedNormalizationVersion: 1,
      storedSystemGeneration: "macos-26.3.0",
      currentSchemaVersion: 1,
      currentNormalizationVersion: 1,
      currentSystemGeneration: "macos-26.3.0"
    ))
    XCTAssertFalse(SemanticIndexLifecyclePolicy.generationMatches(
      storedSchemaVersion: 1,
      storedNormalizationVersion: 1,
      storedSystemGeneration: "macos-26.3.0",
      currentSchemaVersion: 1,
      currentNormalizationVersion: 2,
      currentSystemGeneration: "macos-26.3.0"
    ))
    XCTAssertFalse(SemanticIndexLifecyclePolicy.generationMatches(
      storedSchemaVersion: 1,
      storedNormalizationVersion: 1,
      storedSystemGeneration: "macos-26.3.0",
      currentSchemaVersion: 1,
      currentNormalizationVersion: 1,
      currentSystemGeneration: "macos-26.4.0"
    ))
  }

  func testWorkerDeleteRemovesDocumentAndUnreferencedVector() async throws {
    let container = try semanticContainer()
    let stableID = UUID()
    let context = ModelContext(container)
    context.insert(SemanticVectorRecord(
      key: "vector",
      modelKey: "model",
      languageRawValue: "en",
      revision: 1,
      dimension: 1,
      packedVector: Data()
    ))
    context.insert(SemanticDocumentRecord(
      stableClipID: stableID,
      contentFingerprint: "fingerprint",
      vectorKey: "vector"
    ))
    try context.save()

    let worker = SemanticIndexWorker(container: container)
    try await worker.delete(stableClipIDs: [stableID], deletedAt: .now)

    let verification = ModelContext(container)
    XCTAssertEqual(
      try verification.fetchCount(FetchDescriptor<SemanticDocumentRecord>()),
      0
    )
    XCTAssertEqual(
      try verification.fetchCount(FetchDescriptor<SemanticVectorRecord>()),
      0
    )
  }

  func testGenerationMismatchPurgesStaleIndex() async throws {
    let container = try semanticContainer()
    let context = ModelContext(container)
    context.insert(SemanticVectorRecord(
      key: "stale-vector",
      modelKey: "old-model",
      languageRawValue: "en",
      revision: 0,
      dimension: 1,
      packedVector: Data()
    ))
    context.insert(SemanticDocumentRecord(
      stableClipID: UUID(),
      contentFingerprint: "fingerprint",
      vectorKey: "stale-vector"
    ))
    context.insert(SemanticIndexMetadataRecord(
      schemaVersion: 0,
      normalizationVersion: 0,
      systemGeneration: "stale"
    ))
    try context.save()

    let worker = SemanticIndexWorker(container: container)
    try await worker.prepareCurrentGeneration()

    let verification = ModelContext(container)
    XCTAssertEqual(
      try verification.fetchCount(FetchDescriptor<SemanticDocumentRecord>()),
      0
    )
    XCTAssertEqual(
      try verification.fetchCount(FetchDescriptor<SemanticVectorRecord>()),
      0
    )
    XCTAssertEqual(
      try verification.fetchCount(FetchDescriptor<SemanticIndexMetadataRecord>()),
      1
    )
  }

  func testBackfillReconcilesOrphanedSemanticDocuments() async throws {
    let semanticContainer = try semanticContainer()
    let worker = SemanticIndexWorker(container: semanticContainer)
    try await worker.prepareCurrentGeneration()
    let semanticContext = ModelContext(semanticContainer)
    semanticContext.insert(SemanticVectorRecord(
      key: "orphan-vector",
      modelKey: "model",
      languageRawValue: "en",
      revision: 1,
      dimension: 1,
      packedVector: Data()
    ))
    semanticContext.insert(SemanticDocumentRecord(
      stableClipID: UUID(),
      contentFingerprint: "orphan",
      vectorKey: "orphan-vector"
    ))
    try semanticContext.save()

    let historyContainer = try ModelContainer(
      for: HistoryItem.self,
      configurations: ModelConfiguration(isStoredInMemoryOnly: true)
    )
    try await worker.backfill(from: historyContainer)

    let verification = ModelContext(semanticContainer)
    XCTAssertEqual(
      try verification.fetchCount(FetchDescriptor<SemanticDocumentRecord>()),
      0
    )
    XCTAssertEqual(
      try verification.fetchCount(FetchDescriptor<SemanticVectorRecord>()),
      0
    )
  }

  private func semanticContainer() throws -> ModelContainer {
    let schema = Schema([
      SemanticVectorRecord.self,
      SemanticDocumentRecord.self,
      SemanticIndexMetadataRecord.self
    ])
    return try ModelContainer(
      for: schema,
      configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
    )
  }
}
