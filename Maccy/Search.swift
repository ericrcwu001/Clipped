import AppKit
import Defaults
import Fuse

class Search {
  enum Mode: String, CaseIterable, Identifiable, CustomStringConvertible, Defaults.Serializable {
    case exact
    case fuzzy
    case regexp
    case mixed
    case semantic

    var id: Self { self }

    var description: String {
      switch self {
      case .exact:
        return NSLocalizedString("Exact", tableName: "GeneralSettings", comment: "")
      case .fuzzy:
        return NSLocalizedString("Fuzzy", tableName: "GeneralSettings", comment: "")
      case .regexp:
        return NSLocalizedString("Regex", tableName: "GeneralSettings", comment: "")
      case .mixed:
        return NSLocalizedString("Mixed", tableName: "GeneralSettings", comment: "")
      case .semantic:
        return "Semantic"
      }
    }
  }

  struct SearchResult: Equatable {
    var score: Double?
    var object: Searchable
    var ranges: [Range<String.Index>] = []
  }

  struct ValueSearchResult<Value> {
    var score: Double?
    var value: Value
    var ranges: [Range<String.Index>] = []
  }

  typealias Searchable = HistoryItemDecorator

  private let fuse = Fuse(threshold: 0.7) // threshold found by trial-and-error
  private let fuzzySearchLimit = 5_000

  func search(string: String, within: [Searchable]) -> [SearchResult] {
    guard !string.isEmpty else {
      return within.map { SearchResult(object: $0) }
    }

    switch Defaults[.searchMode] {
    case .mixed:
      return mixedSearch(string: string, within: within)
    case .regexp:
      return simpleSearch(string: string, within: within, options: .regularExpression)
    case .fuzzy:
      return fuzzySearch(string: string, within: within)
    case .semantic:
      let exact = simpleSearch(string: string, within: within, options: .caseInsensitive)
      return exact.isEmpty ? fuzzySearch(string: string, within: within) : exact
    default:
      return simpleSearch(string: string, within: within, options: .caseInsensitive)
    }
  }

  // Search scalar records without constructing HistoryItemDecorator objects.
  // The paginated history uses this to resolve only matching SwiftData models.
  func searchValues<Value>(
    string: String,
    within values: [Value],
    title: (Value) -> String
  ) -> [ValueSearchResult<Value>] {
    guard !string.isEmpty else {
      return values.map { ValueSearchResult(value: $0) }
    }

    switch Defaults[.searchMode] {
    case .mixed:
      let exact = simpleValueSearch(string: string, within: values, title: title, options: .caseInsensitive)
      if !exact.isEmpty { return exact }
      let regexp = simpleValueSearch(string: string, within: values, title: title, options: .regularExpression)
      return regexp.isEmpty ? fuzzyValueSearch(string: string, within: values, title: title) : regexp
    case .regexp:
      return simpleValueSearch(string: string, within: values, title: title, options: .regularExpression)
    case .fuzzy:
      return fuzzyValueSearch(string: string, within: values, title: title)
    case .semantic:
      let exact = simpleValueSearch(string: string, within: values, title: title, options: .caseInsensitive)
      return exact.isEmpty ? fuzzyValueSearch(string: string, within: values, title: title) : exact
    default:
      return simpleValueSearch(string: string, within: values, title: title, options: .caseInsensitive)
    }
  }

  private func simpleValueSearch<Value>(
    string: String,
    within values: [Value],
    title: (Value) -> String,
    options: NSString.CompareOptions
  ) -> [ValueSearchResult<Value>] {
    values.compactMap { value in
      let candidate = title(value)
      guard let range = candidate.range(of: string, options: options, range: nil, locale: nil) else {
        return nil
      }
      return ValueSearchResult(value: value, ranges: [range])
    }
  }

  private func fuzzyValueSearch<Value>(
    string: String,
    within values: [Value],
    title: (Value) -> String
  ) -> [ValueSearchResult<Value>] {
    let pattern = fuse.createPattern(from: string)
    return values.compactMap { value in
      var candidate = title(value)
      if candidate.count > fuzzySearchLimit {
        candidate = String(candidate.prefix(fuzzySearchLimit))
      }
      guard let result = fuse.search(pattern, in: candidate) else { return nil }
      let ranges = result.ranges.map { range in
        let lower = candidate.index(candidate.startIndex, offsetBy: range.lowerBound)
        let upper = candidate.index(candidate.startIndex, offsetBy: range.upperBound + 1)
        return lower..<upper
      }
      return ValueSearchResult(score: result.score, value: value, ranges: ranges)
    }.sorted { ($0.score ?? 0) < ($1.score ?? 0) }
  }

  private func fuzzySearch(string: String, within: [Searchable]) -> [SearchResult] {
    let pattern = fuse.createPattern(from: string)
    let searchResults: [SearchResult] = within.compactMap { item in
      fuzzySearch(for: pattern, in: item.title, of: item)
    }
    let sortedResults = searchResults.sorted(by: { ($0.score ?? 0) < ($1.score ?? 0) })
    return sortedResults
  }

  private func fuzzySearch(
    for pattern: Fuse.Pattern?,
    in searchString: String,
    of item: Searchable
  ) -> SearchResult? {
    var searchString = searchString
    if searchString.count > fuzzySearchLimit {
      // shortcut to avoid slow search
      let stopIndex = searchString.index(searchString.startIndex, offsetBy: fuzzySearchLimit)
      searchString = "\(searchString[...stopIndex])"
    }

    if let fuzzyResult = fuse.search(pattern, in: searchString) {
      return SearchResult(
        score: fuzzyResult.score,
        object: item,
        ranges: fuzzyResult.ranges.map {
          let startIndex = searchString.startIndex
          let lowerBound = searchString.index(startIndex, offsetBy: $0.lowerBound)
          let upperBound = searchString.index(startIndex, offsetBy: $0.upperBound + 1)

          return lowerBound..<upperBound
        }
      )
    } else {
      return nil
    }
  }

  private func simpleSearch(
    string: String,
    within: [Searchable],
    options: NSString.CompareOptions
  ) -> [SearchResult] {
    return within.compactMap { simpleSearch(for: string, in: $0.title, of: $0, options: options) }
  }

  private func simpleSearch(
    for string: String,
    in searchString: String,
    of item: Searchable,
    options: NSString.CompareOptions
  ) -> SearchResult? {
    if let range = searchString.range(of: string, options: options, range: nil, locale: nil) {
      return SearchResult(object: item, ranges: [range])
    } else {
      return nil
    }
  }

  private func mixedSearch(string: String, within: [Searchable]) -> [SearchResult] {
    var results = simpleSearch(string: string, within: within, options: .caseInsensitive)
    guard results.isEmpty else {
      return results
    }

    results = simpleSearch(string: string, within: within, options: .regularExpression)
    guard results.isEmpty else {
      return results
    }

    results = fuzzySearch(string: string, within: within)
    guard results.isEmpty else {
      return results
    }

    return []
  }
}
