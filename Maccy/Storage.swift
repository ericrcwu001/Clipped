import Foundation
import SwiftData

@MainActor
class Storage {
  static let shared = Storage()

  var container: ModelContainer
  var context: ModelContext { container.mainContext }
  var size: String {
    guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).allValues.first?.value as? Int64, size > 1 else {
      return ""
    }

    return ByteCountFormatter().string(fromByteCount: size)
  }

  private let url = URL.applicationSupportDirectory.appending(path: "Clipped/Storage.sqlite")

  init() {
    container = Self.makeContainer(url: url)
    try? cleanupOrphanedContents()
  }

  // Maccy 2.6.1 can leave detached content rows while collapsing duplicate
  // clipboard items. A SwiftData bulk delete removes only rows with no owner,
  // without hydrating their potentially large payloads.
  @discardableResult
  func cleanupOrphanedContents() throws -> Int {
    let predicate = #Predicate<HistoryItemContent> { $0.item == nil }
    let descriptor = FetchDescriptor<HistoryItemContent>(predicate: predicate)
    let count = try context.fetchCount(descriptor)
    guard count > 0 else { return 0 }

    try context.delete(model: HistoryItemContent.self, where: predicate)
    context.processPendingChanges()
    try context.save()
    return count
  }

  // SwiftData has no public API to evict registered objects from a context.
  // Swapping the entire container is the only way to free hydrated relationship
  // blobs without quitting the app. Caller is responsible for ensuring no live
  // references to old managed objects exist (otherwise they keep the old
  // container alive).
  func recreateContainer() {
    try? context.save()
    container = Self.makeContainer(url: url)
  }

  private static func makeContainer(url: URL) -> ModelContainer {
    var config = ModelConfiguration(url: url)

    #if DEBUG
    if CommandLine.arguments.contains("enable-testing") {
      config = ModelConfiguration(isStoredInMemoryOnly: true)
    }
    #endif

    do {
      return try ModelContainer(for: HistoryItem.self, configurations: config)
    } catch let error {
      fatalError("Cannot load database: \(error.localizedDescription).")
    }
  }
}

// Generates `thumbnailData` for items that pre-date the migration. Runs on
// its own model context (created by `@ModelActor`) so it can hydrate items
// + their `contents` relationship in the background without bloating the
// main context that the UI uses.
//
// Items the actor processes get one of two outcomes:
//   - Image item: `thumbnailData` set to rendered JPEG bytes.
//   - Non-image item: `thumbnailData` set to empty `Data()` as a sentinel
//     so it gets filtered out of subsequent passes by the predicate, and
//     short-circuits the decoder in `HistoryItemDecorator.ensureThumbnailImage`.
@ModelActor
actor HistoryMetadataBackfiller {
  func backfillBatch(limit: Int = 10) async -> Int {
    let predicates: [Predicate<HistoryItem>] = [
      #Predicate { $0.stableID == nil },
      #Predicate { $0.contentFingerprint == nil },
      #Predicate { $0.thumbnailData == nil },
      #Predicate { $0.containsImage == nil }
    ]
    var items: [HistoryItem] = []
    for predicate in predicates {
      var descriptor = FetchDescriptor<HistoryItem>(predicate: predicate)
      descriptor.fetchLimit = limit
      if let batch = try? modelContext.fetch(descriptor), !batch.isEmpty {
        items = batch
        break
      }
    }
    guard !items.isEmpty else { return 0 }

    var processed = 0
    for item in items {
      item.ensureStableID()
      item.ensureContentFingerprint()
      item.ensureThumbnailData()
      processed += 1
    }

    try? modelContext.save()
    return processed
  }
}

struct HistorySearchRecord: Sendable {
  let id: PersistentIdentifier
  let title: String
  let stableID: UUID?
  let application: String?
  let lastCopiedAt: Date
  let numberOfCopies: Int
  let isPinned: Bool
}

// Fetches only scalar search records on a private SwiftData context. Full
// models are resolved on the main context only after their titles match.
@ModelActor
actor SearchHistoryLoader {
  func sortedRecords(sortBy: Sorter.By, pinTo: PinsPosition) async -> [HistorySearchRecord] {
    let pinned = fetchRecords(
      predicate: #Predicate<HistoryItem> { $0.pin != nil },
      sortBy: sortDescriptors(sortBy)
    )
    let unpinned = fetchRecords(
      predicate: #Predicate<HistoryItem> { $0.pin == nil },
      sortBy: sortDescriptors(sortBy)
    )

    if pinTo == .bottom {
      return unpinned + pinned
    } else {
      return pinned + unpinned
    }
  }

  private func fetchRecords(
    predicate: Predicate<HistoryItem>,
    sortBy: [SortDescriptor<HistoryItem>]
  ) -> [HistorySearchRecord] {
    let descriptor = FetchDescriptor<HistoryItem>(
      predicate: predicate,
      sortBy: sortBy
    )
    let items = (try? modelContext.fetch(descriptor)) ?? []
    return items.map {
      HistorySearchRecord(
        id: $0.persistentModelID,
        title: $0.title,
        stableID: $0.stableID,
        application: $0.application,
        lastCopiedAt: $0.lastCopiedAt,
        numberOfCopies: $0.numberOfCopies,
        isPinned: $0.pin != nil
      )
    }
  }

  private func sortDescriptors(_ sortBy: Sorter.By) -> [SortDescriptor<HistoryItem>] {
    switch sortBy {
    case .firstCopiedAt:
      return [
        SortDescriptor(\.firstCopiedAt, order: .reverse),
        SortDescriptor(\.lastCopiedAt, order: .reverse),
        SortDescriptor(\.title)
      ]
    case .numberOfCopies:
      return [
        SortDescriptor(\.numberOfCopies, order: .reverse),
        SortDescriptor(\.lastCopiedAt, order: .reverse),
        SortDescriptor(\.title)
      ]
    default:
      return [
        SortDescriptor(\.lastCopiedAt, order: .reverse),
        SortDescriptor(\.firstCopiedAt, order: .reverse),
        SortDescriptor(\.title)
      ]
    }
  }
}
