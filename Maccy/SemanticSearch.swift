import Accelerate
import CryptoKit
import Defaults
import Foundation
import NaturalLanguage
import Observation
import SwiftData

struct SemanticDocumentInput: Sendable {
  let stableClipID: UUID
  let contentFingerprint: String
  let text: String
  let enqueuedAt: Date

  init(
    stableClipID: UUID,
    contentFingerprint: String,
    text: String,
    enqueuedAt: Date = .now
  ) {
    self.stableClipID = stableClipID
    self.contentFingerprint = contentFingerprint
    self.text = text
    self.enqueuedAt = enqueuedAt
  }
}

struct SemanticCandidate: Sendable {
  let stableClipID: UUID
}

struct SemanticRankingFeatures: Sendable {
  let semantic: Double
  let lexical: Double
  let recency: Double
  let destinationAffinity: Double
  let sourceDestinationAffinity: Double
  let frequency: Double
  let literalMatch: Bool
  let exactEquality: Bool
}

enum SemanticRanker {
  static func score(_ features: SemanticRankingFeatures) -> Double {
    if features.exactEquality { return 3 }
    let relevance = (0.55 * clamp(features.semantic))
      + (0.30 * clamp(features.lexical))
      + (0.05 * clamp(features.recency))
      + (0.04 * clamp(features.destinationAffinity))
      + (0.03 * clamp(features.sourceDestinationAffinity))
      + (0.03 * clamp(features.frequency))
    // A literal substring is a protected tier: even the weakest literal hit
    // must outrank the strongest purely semantic/contextual candidate.
    return features.literalMatch ? 1.1 + relevance : relevance
  }

  private static func clamp(_ value: Double) -> Double {
    max(0, min(1, value))
  }
}

@Model
final class SemanticVectorRecord {
  @Attribute(.unique) var key: String
  var modelKey: String
  var languageRawValue: String
  var revision: Int
  var dimension: Int
  @Attribute(.externalStorage) var packedVector: Data
  var indexedAt: Date

  init(
    key: String,
    modelKey: String,
    languageRawValue: String,
    revision: Int,
    dimension: Int,
    packedVector: Data,
    indexedAt: Date = .now
  ) {
    self.key = key
    self.modelKey = modelKey
    self.languageRawValue = languageRawValue
    self.revision = revision
    self.dimension = dimension
    self.packedVector = packedVector
    self.indexedAt = indexedAt
  }
}

@Model
final class SemanticDocumentRecord {
  @Attribute(.unique) var stableClipID: UUID
  var contentFingerprint: String
  var textHash: String = ""
  var vectorKey: String
  var indexedAt: Date

  init(
    stableClipID: UUID,
    contentFingerprint: String,
    textHash: String = "",
    vectorKey: String,
    indexedAt: Date = .now
  ) {
    self.stableClipID = stableClipID
    self.contentFingerprint = contentFingerprint
    self.textHash = textHash
    self.vectorKey = vectorKey
    self.indexedAt = indexedAt
  }
}

@Model
final class SemanticIndexMetadataRecord {
  @Attribute(.unique) var key: String
  var schemaVersion: Int
  var normalizationVersion: Int
  var systemGeneration: String
  var updatedAt: Date

  init(
    schemaVersion: Int,
    normalizationVersion: Int,
    systemGeneration: String,
    updatedAt: Date = .now
  ) {
    key = "semantic-index"
    self.schemaVersion = schemaVersion
    self.normalizationVersion = normalizationVersion
    self.systemGeneration = systemGeneration
    self.updatedAt = updatedAt
  }
}

enum SemanticIndexError: LocalizedError {
  case diskRecoveryFailed(String)

  var errorDescription: String? {
    switch self {
    case .diskRecoveryFailed(let message):
      "The local semantic index could not be opened after recovery: \(message)"
    }
  }
}

enum SemanticIndexLifecyclePolicy {
  static func accepts(
    enqueuedAt: Date,
    lastResetAt: Date?,
    deletedAt: Date?
  ) -> Bool {
    if let lastResetAt, enqueuedAt <= lastResetAt { return false }
    if let deletedAt, enqueuedAt <= deletedAt { return false }
    return true
  }

  static func generationMatches(
    storedSchemaVersion: Int,
    storedNormalizationVersion: Int,
    storedSystemGeneration: String,
    currentSchemaVersion: Int,
    currentNormalizationVersion: Int,
    currentSystemGeneration: String
  ) -> Bool {
    storedSchemaVersion == currentSchemaVersion
      && storedNormalizationVersion == currentNormalizationVersion
      && storedSystemGeneration == currentSystemGeneration
  }
}

@MainActor
@Observable
final class SemanticIndex {
  static let shared = SemanticIndex()

  @ObservationIgnored
  private var worker: SemanticIndexWorker?
  @ObservationIgnored
  private var indexTasks: [UUID: Task<Void, Never>] = [:]
  private var backfillTask: Task<Void, Never>?
  private var backfillID: UUID?
  private var backfillRequested = false
  private(set) var lastError: Error?

  private init() {
    #if DEBUG
    if CommandLine.arguments.contains("enable-testing") {
      do {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        worker = SemanticIndexWorker(container: try Self.makeContainer(configuration: configuration))
        lastError = nil
      } catch {
        worker = nil
        lastError = error
      }
      return
    }
    #endif
    let directory = URL.applicationSupportDirectory.appending(path: "Clipped")
    let url = directory.appending(path: "SemanticIndex.sqlite")
    do {
      let container = try Self.makeDiskContainerRecovering(directory: directory, url: url)
      worker = SemanticIndexWorker(container: container)
      lastError = nil
    } catch {
      worker = nil
      lastError = error
    }
  }

  func enqueue(_ input: SemanticDocumentInput) {
    guard !Self.isRunningTests,
          Defaults[.semanticSearchEnabled],
          let worker = recoverWorkerIfNeeded() else { return }
    let taskID = UUID()
    let task = Task(priority: .utility) { @MainActor [weak self] in
      defer { self?.indexTasks[taskID] = nil }
      do {
        try await worker.index(input)
        self?.lastError = nil
      } catch {
        self?.recordWorkerFailure(error)
      }
    }
    indexTasks[taskID] = task
  }

  func scores(query: String, candidates: [SemanticCandidate]) async -> [UUID: Double] {
    guard !Self.isRunningTests,
          Defaults[.semanticSearchEnabled],
          let worker = recoverWorkerIfNeeded() else { return [:] }
    do {
      let result = try await worker.scores(query: query, candidates: candidates)
      lastError = nil
      return result
    } catch {
      recordWorkerFailure(error)
      return [:]
    }
  }

  func delete(stableClipIDs: Set<UUID>) {
    Task(priority: .utility) { [weak self] in
      await self?.deleteNow(stableClipIDs: stableClipIDs)
    }
  }

  func deleteNow(stableClipIDs: Set<UUID>) async {
    guard !stableClipIDs.isEmpty, let worker = recoverWorkerIfNeeded() else { return }
    do {
      try await worker.delete(stableClipIDs: stableClipIDs, deletedAt: .now)
      lastError = nil
    } catch {
      recordWorkerFailure(error)
    }
  }

  func reset() async {
    await cancelIndexTasks()
    await cancelBackfill()
    guard let worker = recoverWorkerIfNeeded() else { return }
    do {
      try await worker.reset(at: .now)
      lastError = nil
    } catch {
      recordWorkerFailure(error)
    }
  }

  func backfillHistory() {
    guard !Self.isRunningTests, Defaults[.semanticSearchEnabled] else { return }
    if backfillTask != nil {
      backfillRequested = true
      return
    }
    guard let worker = recoverWorkerIfNeeded() else { return }
    let historyContainer = Storage.shared.container
    let id = UUID()
    backfillID = id
    backfillTask = Task(priority: .background) { [weak self] in
      do {
        try await worker.backfill(from: historyContainer)
        if !Task.isCancelled {
          self?.lastError = nil
        }
      } catch is CancellationError {
        // Cancellation is expected when a user rebuilds the disposable index.
      } catch {
        self?.recordWorkerFailure(error)
      }
      guard self?.backfillID == id else { return }
      let shouldRunAgain = self?.backfillRequested == true
      self?.backfillRequested = false
      self?.backfillTask = nil
      self?.backfillID = nil
      if shouldRunAgain {
        self?.backfillHistory()
      }
    }
  }

  func cancelBackfill() async {
    backfillRequested = false
    backfillTask?.cancel()
    await backfillTask?.value
    backfillTask = nil
    backfillID = nil
  }

  func disable() async {
    await cancelIndexTasks()
    await cancelBackfill()
    await worker?.releaseCachedModels()
  }

  private func cancelIndexTasks() async {
    let tasks = Array(indexTasks.values)
    tasks.forEach { $0.cancel() }
    for task in tasks {
      await task.value
    }
    indexTasks.removeAll()
  }

  private func recordWorkerFailure(_ error: Error) {
    lastError = error
    worker = nil
  }

  private func recoverWorkerIfNeeded() -> SemanticIndexWorker? {
    if let worker { return worker }
    let directory = URL.applicationSupportDirectory.appending(path: "Clipped")
    let url = directory.appending(path: "SemanticIndex.sqlite")
    do {
      let container = try Self.makeDiskContainerRecovering(directory: directory, url: url)
      let recovered = SemanticIndexWorker(container: container)
      worker = recovered
      lastError = nil
      return recovered
    } catch {
      lastError = error
      return nil
    }
  }

  private static func makeDiskContainerRecovering(
    directory: URL,
    url: URL
  ) throws -> ModelContainer {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    do {
      return try makeContainer(configuration: ModelConfiguration(url: url))
    } catch {
      let sidecars = [
        url,
        URL(filePath: url.path + "-wal"),
        URL(filePath: url.path + "-shm"),
        URL(filePath: url.path + "_SUPPORT")
      ]
      for candidate in sidecars {
        try? FileManager.default.removeItem(at: candidate)
      }
      do {
        return try makeContainer(configuration: ModelConfiguration(url: url))
      } catch {
        throw SemanticIndexError.diskRecoveryFailed(error.localizedDescription)
      }
    }
  }

  private static func makeContainer(configuration: ModelConfiguration) throws -> ModelContainer {
    let schema = Schema([
      SemanticVectorRecord.self,
      SemanticDocumentRecord.self,
      SemanticIndexMetadataRecord.self
    ])
    return try ModelContainer(for: schema, configurations: configuration)
  }

  private static var isRunningTests: Bool {
    #if DEBUG
    CommandLine.arguments.contains("enable-testing")
    #else
    false
    #endif
  }
}

actor SemanticIndexWorker {
  private static let schemaVersion = 2
  private static let normalizationVersion = 1
  private static let maximumTextLength = 1_000

  private let container: ModelContainer
  private var embeddings: [NLLanguage: NLEmbedding] = [:]
  private var releaseTask: Task<Void, Never>?
  private var lastResetAt: Date?
  private var deletedAtByStableID: [UUID: Date] = [:]

  init(container: ModelContainer) {
    self.container = container
  }

  func index(_ input: SemanticDocumentInput) throws {
    guard !Task.isCancelled else { return }
    guard SemanticIndexLifecyclePolicy.accepts(
      enqueuedAt: input.enqueuedAt,
      lastResetAt: lastResetAt,
      deletedAt: deletedAtByStableID[input.stableClipID]
    ) else { return }
    try ensureCurrentGeneration()
    let text = Self.normalizedText(input.text)
    guard text.count >= 3,
          let embeddingContext = embeddingContext(for: text) else { return }
    let (language, embedding) = embeddingContext
    scheduleModelRelease()
    guard let rawVector = embedding.vector(for: text) else { return }
    guard !Task.isCancelled else { return }

    let vector = Self.normalizedVector(rawVector)
    guard !vector.isEmpty else { return }

    let modelKey = Self.modelKey(
      language: language,
      revision: embedding.revision,
      dimension: vector.count
    )
    let textHash = Self.sha256(text)
    let vectorKey = "\(modelKey)/\(textHash)"
    let context = ModelContext(container)

    var vectorDescriptor = FetchDescriptor<SemanticVectorRecord>(
      predicate: #Predicate { $0.key == vectorKey }
    )
    vectorDescriptor.fetchLimit = 1
    if try context.fetch(vectorDescriptor).first == nil {
      context.insert(SemanticVectorRecord(
        key: vectorKey,
        modelKey: modelKey,
        languageRawValue: language.rawValue,
        revision: embedding.revision,
        dimension: vector.count,
        packedVector: Self.pack(vector)
      ))
    }

    let stableID = input.stableClipID
    var documentDescriptor = FetchDescriptor<SemanticDocumentRecord>(
      predicate: #Predicate { $0.stableClipID == stableID }
    )
    documentDescriptor.fetchLimit = 1
    let previousVectorKey: String?
    if let document = try context.fetch(documentDescriptor).first {
      previousVectorKey = document.vectorKey
      document.contentFingerprint = input.contentFingerprint
      document.textHash = textHash
      document.vectorKey = vectorKey
      document.indexedAt = .now
    } else {
      previousVectorKey = nil
      context.insert(SemanticDocumentRecord(
        stableClipID: input.stableClipID,
        contentFingerprint: input.contentFingerprint,
        textHash: textHash,
        vectorKey: vectorKey
      ))
    }
    context.processPendingChanges()
    if let previousVectorKey, previousVectorKey != vectorKey {
      var retainedDescriptor = FetchDescriptor<SemanticDocumentRecord>(
        predicate: #Predicate { $0.vectorKey == previousVectorKey }
      )
      retainedDescriptor.fetchLimit = 1
      if try context.fetch(retainedDescriptor).isEmpty {
        var staleDescriptor = FetchDescriptor<SemanticVectorRecord>(
          predicate: #Predicate { $0.key == previousVectorKey }
        )
        staleDescriptor.fetchLimit = 1
        if let stale = try context.fetch(staleDescriptor).first {
          context.delete(stale)
        }
      }
    }
    try context.save()
    if let deletedAt = deletedAtByStableID[input.stableClipID], input.enqueuedAt > deletedAt {
      deletedAtByStableID[input.stableClipID] = nil
    }
  }

  func scores(query: String, candidates: [SemanticCandidate]) throws -> [UUID: Double] {
    guard !Task.isCancelled else { return [:] }
    try ensureCurrentGeneration()
    let text = Self.normalizedText(query)
    guard text.count >= 3,
          let embeddingContext = embeddingContext(for: text) else { return [:] }
    let (language, embedding) = embeddingContext
    scheduleModelRelease()
    guard let rawQueryVector = embedding.vector(for: text) else { return [:] }
    guard !Task.isCancelled else { return [:] }

    let queryVector = Self.normalizedVector(rawQueryVector)
    let modelKey = Self.modelKey(
      language: language,
      revision: embedding.revision,
      dimension: queryVector.count
    )
    let candidateIDs = Set(candidates.map(\.stableClipID))
    let context = ModelContext(container)
    let documents = try context.fetch(FetchDescriptor<SemanticDocumentRecord>())
      .filter { candidateIDs.contains($0.stableClipID) }
    guard !documents.isEmpty else { return [:] }

    let vectorKeys = Set(documents.map(\.vectorKey))
    let vectors = try context.fetch(FetchDescriptor<SemanticVectorRecord>())
      .filter { $0.modelKey == modelKey && vectorKeys.contains($0.key) }
    let vectorsByKey = Dictionary(uniqueKeysWithValues: vectors.map { ($0.key, $0) })
    var result: [UUID: Double] = [:]
    result.reserveCapacity(documents.count)

    for document in documents {
      guard !Task.isCancelled else { return [:] }
      guard let record = vectorsByKey[document.vectorKey] else { continue }
      let documentVector = Self.unpack(record.packedVector)
      guard documentVector.count == queryVector.count else { continue }
      var dot: Float = 0
      vDSP_dotpr(
        queryVector,
        1,
        documentVector,
        1,
        &dot,
        vDSP_Length(queryVector.count)
      )
      // Dynamic sentence embeddings cluster unrelated text near zero cosine.
      // Ignore weak matches so partial index coverage cannot inject noise.
      guard dot >= 0.2 else { continue }
      result[document.stableClipID] = Double(max(0, min(1, (dot + 1) / 2)))
    }
    return result
  }

  func delete(stableClipIDs: Set<UUID>, deletedAt: Date) throws {
    for stableClipID in stableClipIDs {
      deletedAtByStableID[stableClipID] = max(
        deletedAtByStableID[stableClipID] ?? .distantPast,
        deletedAt
      )
    }
    let context = ModelContext(container)
    let documents = try context.fetch(FetchDescriptor<SemanticDocumentRecord>())
    documents.filter { stableClipIDs.contains($0.stableClipID) }.forEach(context.delete)
    context.processPendingChanges()

    let retainedKeys = Set(
      try context.fetch(FetchDescriptor<SemanticDocumentRecord>()).map(\.vectorKey)
    )
    let vectors = try context.fetch(FetchDescriptor<SemanticVectorRecord>())
    vectors.filter { !retainedKeys.contains($0.key) }.forEach(context.delete)
    try context.save()
  }

  func reset(at resetAt: Date) throws {
    lastResetAt = max(lastResetAt ?? .distantPast, resetAt)
    deletedAtByStableID.removeAll()
    let context = ModelContext(container)
    try context.delete(model: SemanticDocumentRecord.self)
    try context.delete(model: SemanticVectorRecord.self)
    try context.delete(model: SemanticIndexMetadataRecord.self)
    try context.save()
    try ensureCurrentGeneration()
    embeddings.removeAll()
  }

  func backfill(from historyContainer: ModelContainer) async throws {
    try ensureCurrentGeneration()
    var offset = 0
    let batchSize = 5
    let indexContext = ModelContext(container)
    var indexed = Dictionary(uniqueKeysWithValues:
      try indexContext.fetch(FetchDescriptor<SemanticDocumentRecord>())
        .map { ($0.stableClipID, "\($0.contentFingerprint)|\($0.textHash)") }
    )
    while !Task.isCancelled {
      let historyContext = ModelContext(historyContainer)
      var descriptor = FetchDescriptor<HistoryItem>(
        sortBy: [SortDescriptor(\.lastCopiedAt, order: .reverse)]
      )
      descriptor.fetchOffset = offset
      descriptor.fetchLimit = batchSize
      let items = try historyContext.fetch(descriptor)
      guard !items.isEmpty else { break }

      for item in items {
        guard let stableClipID = item.stableID,
              let fingerprint = item.contentFingerprint,
              !fingerprint.isEmpty else { continue }
        let text = item.previewableText(upTo: Self.maximumTextLength)
        let textHash = Self.sha256(Self.normalizedText(text))
        let revisionKey = "\(fingerprint)|\(textHash)"
        guard indexed[stableClipID] != revisionKey else { continue }
        try index(SemanticDocumentInput(
          stableClipID: stableClipID,
          contentFingerprint: fingerprint,
          text: text
        ))
        indexed[stableClipID] = revisionKey
      }
      offset += items.count
      try await Task.sleep(for: .milliseconds(250))
    }
    guard !Task.isCancelled else { throw CancellationError() }

    // Deletions can be interrupted by termination. Reconcile the disposable
    // index against the authoritative history store after every full pass.
    let historyContext = ModelContext(historyContainer)
    let survivingIDs = Set(
      try historyContext.fetch(FetchDescriptor<HistoryItem>()).compactMap(\.stableID)
    )
    let documents = try indexContext.fetch(FetchDescriptor<SemanticDocumentRecord>())
    let orphanedIDs = Set(documents.lazy
      .map(\.stableClipID)
      .filter { !survivingIDs.contains($0) })
    if !orphanedIDs.isEmpty {
      try delete(stableClipIDs: orphanedIDs, deletedAt: .now)
    }
  }

  func prepareCurrentGeneration() throws {
    try ensureCurrentGeneration()
  }

  private func ensureCurrentGeneration() throws {
    let context = ModelContext(container)
    let key = "semantic-index"
    var descriptor = FetchDescriptor<SemanticIndexMetadataRecord>(
      predicate: #Predicate { $0.key == key }
    )
    descriptor.fetchLimit = 1
    let metadata = try context.fetch(descriptor).first
    let currentGeneration = Self.systemGeneration
    if let metadata,
       SemanticIndexLifecyclePolicy.generationMatches(
         storedSchemaVersion: metadata.schemaVersion,
         storedNormalizationVersion: metadata.normalizationVersion,
         storedSystemGeneration: metadata.systemGeneration,
         currentSchemaVersion: Self.schemaVersion,
         currentNormalizationVersion: Self.normalizationVersion,
         currentSystemGeneration: currentGeneration
       ) {
      return
    }

    try context.delete(model: SemanticDocumentRecord.self)
    try context.delete(model: SemanticVectorRecord.self)
    try context.delete(model: SemanticIndexMetadataRecord.self)
    context.insert(SemanticIndexMetadataRecord(
      schemaVersion: Self.schemaVersion,
      normalizationVersion: Self.normalizationVersion,
      systemGeneration: currentGeneration
    ))
    try context.save()
  }

  private func embedding(for language: NLLanguage) -> NLEmbedding? {
    if let cached = embeddings[language] { return cached }
    guard let embedding = NLEmbedding.sentenceEmbedding(for: language) else { return nil }
    embeddings[language] = embedding
    return embedding
  }

  private func embeddingContext(for text: String) -> (NLLanguage, NLEmbedding)? {
    guard let detected = Self.language(for: text) else { return nil }
    if let embedding = embedding(for: detected) {
      return (detected, embedding)
    }
    // Code, URLs, and short product names are often confidently mislabeled
    // as an unsupported language even though they are ASCII. English is a
    // safe local fallback; non-ASCII text never crosses language models.
    if detected != .english,
       text.unicodeScalars.allSatisfy({ $0.value < 128 }),
       let english = embedding(for: .english) {
      return (.english, english)
    }
    return nil
  }

  private func scheduleModelRelease() {
    releaseTask?.cancel()
    releaseTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(30))
      guard !Task.isCancelled else { return }
      await self?.releaseModels()
    }
  }

  func releaseCachedModels() {
    releaseTask?.cancel()
    releaseTask = nil
    embeddings.removeAll()
  }

  private func releaseModels() {
    releaseCachedModels()
  }

  private static func normalizedText(_ text: String) -> String {
    String(
      text
        .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .prefix(maximumTextLength)
    )
  }

  private static func language(for text: String) -> NLLanguage? {
    let recognizer = NLLanguageRecognizer()
    recognizer.processString(text)
    if let hypothesis = recognizer.languageHypotheses(withMaximum: 1).first,
       hypothesis.value >= 0.45 {
      return hypothesis.key
    }
    if text.unicodeScalars.allSatisfy({ $0.value < 128 }) {
      return .english
    }
    return nil
  }

  private static func modelKey(language: NLLanguage, revision: Int, dimension: Int) -> String {
    "nl-sentence/\(language.rawValue)/revision-\(revision)/dimension-\(dimension)/normalizer-\(normalizationVersion)"
  }

  private static var systemGeneration: String {
    let version = ProcessInfo.processInfo.operatingSystemVersion
    let languages: [NLLanguage] = [
      .english, .spanish, .french, .german, .italian,
      .portuguese, .simplifiedChinese, .traditionalChinese
    ]
    let revisions = languages
      .map { "\($0.rawValue):\(NLEmbedding.currentSentenceEmbeddingRevision(for: $0))" }
      .joined(separator: ",")
    return "macos-\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)|\(revisions)"
  }

  private static func normalizedVector(_ vector: [Double]) -> [Float] {
    let floats = vector.map(Float.init)
    let magnitude = sqrt(floats.reduce(0) { $0 + ($1 * $1) })
    guard magnitude > 0 else { return [] }
    return floats.map { $0 / magnitude }
  }

  private static func pack(_ vector: [Float]) -> Data {
    vector.withUnsafeBufferPointer { Data(buffer: $0) }
  }

  private static func unpack(_ data: Data) -> [Float] {
    data.withUnsafeBytes { rawBuffer in
      Array(rawBuffer.bindMemory(to: Float.self))
    }
  }

  private static func sha256(_ text: String) -> String {
    SHA256.hash(data: Data(text.utf8))
      .map { String(format: "%02x", $0) }
      .joined()
  }
}
