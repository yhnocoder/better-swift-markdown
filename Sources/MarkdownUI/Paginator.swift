import CoreGraphics
import Foundation
import MarkdownCore
import Synchronization

public enum MarkdownPaginationError: Error, Sendable, Hashable {
  case noProgress(page: Int)
}

public struct PagedHeading: Sendable, Hashable {
  public var heading: MarkdownHeading
  public var page: Int
}

public struct PagedOversizedItem: Sendable, Hashable {
  public var item: OversizedItem
  public var page: Int
}

public struct PagedRelaxedRule: Sendable, Hashable {
  public var rule: RelaxedRule
  public var page: Int
}

public final class MarkdownPaginator: Sendable {
  static let mostIdleSteps = 100

  public let flow: MarkdownFlow
  let template: @Sendable (Int) -> PageTemplate
  let queue = LayoutQueue()
  private let state = Mutex(Pagination())
  private let recent = RecentPages()

  public init(_ flow: MarkdownFlow, template: @escaping @Sendable (Int) -> PageTemplate) {
    self.flow = flow
    self.template = template
  }

  public convenience init(
    _ flow: MarkdownFlow, page size: CGSize, margins: PageMargins, columns: Int = 1, gap: CGFloat = 0
  ) {
    self.init(flow) { PageTemplate(size: size, margins: margins, page: $0, columns: columns, gap: gap) }
  }

  var pagination: Pagination { state.withLock { $0 } }

  public var pageCount: Int? { state.withLock { $0.isFinished ? $0.records.count : nil } }
  public var pagesLaidOut: Int { state.withLock { $0.records.count } }

  public var forced: [PagedOversizedItem] {
    pagination.records.enumerated().flatMap { page, record in
      record.forced.map {
        let size = CGSize(width: $0.width, height: $0.height)
        return PagedOversizedItem(item: OversizedItem(source: flow.source($0.source), neededSize: size), page: page)
      }
    }
  }

  public var relaxed: [PagedRelaxedRule] {
    pagination.records.enumerated().flatMap { page, record in
      record.relaxed.map {
        PagedRelaxedRule(rule: RelaxedRule(rule: $0.rule, source: flow.source($0.source)), page: page)
      }
    }
  }

  public func page(at index: Int) async throws -> MarkdownPage? {
    guard index >= 0 else { return nil }
    return try await layingOut { cancellation in
      guard let start = self.state.withLock({ index < $0.records.count ? $0.boundaries[index] : nil }) else {
        return nil
      }
      guard self.flow.holds(start) else {
        self.state.withLock { $0.goBack(to: index - 1) }
        return nil
      }
      if let page = self.recent.page(index) { return .found(page) }
      let page = try self.fill(PageStart(index: index, position: start), cancellation).page
      self.recent.keep(page)
      return .found(page)
    }
  }

  public func page(containing offset: Int) async throws -> Int? {
    try await layingOut { _ in
      guard let place = self.flow.place(of: offset) else { return .nowhere }
      return self.page(holding: place).map { .found($0) }
    }
  }

  public func layoutAll() async throws {
    _ = try await layingOut { _ -> Search<Never>? in nil }
  }

  public func headings() async throws -> [PagedHeading] {
    try await layoutAll()
    return try await queue.run { _ in
      self.flow.headings.compactMap { heading in
        guard let place = self.flow.place(of: heading.source.lowerBound) else { return nil }
        return self.page(holding: place).map { PagedHeading(heading: heading, page: $0) }
      }
    }
  }

  private func page(holding place: FlowPlace) -> Int? {
    let isFloat = flow.placement(of: place.block) != .inline
    return state.withLock { $0.page(holding: place, isFloat: isFloat) }
  }

  func goOn(from saved: Pagination) {
    state.withLock { if saved.records.count >= $0.records.count { $0 = saved } }
  }

  private enum Search<Found: Sendable>: Sendable {
    case found(Found)
    case nowhere
  }

  private func layingOut<Found: Sendable>(
    until search: @escaping @Sendable (Cancellation) throws -> Search<Found>?
  ) async throws -> Found? {
    while true {
      let result = try await queue.run { cancellation -> Search<Found>? in
        if let result = try search(cancellation) { return result }
        return try self.layOutNext(cancellation) ? nil : .nowhere
      }
      switch result {
      case .found(let found): return found
      case .nowhere: return nil
      case nil: continue
      }
    }
  }

  private func layOutNext(_ cancellation: Cancellation) throws -> Bool {
    guard let start = state.withLock({ $0.next }) else { return false }
    guard flow.holds(start.position) else {
      state.withLock { $0.goBack(to: start.index - 1) }
      return true
    }
    let filled = try fill(start, cancellation)
    recent.keep(filled.page)
    state.withLock { $0.add(filled.record, endingAt: filled.next, isFinished: filled.isFinished) }
    return true
  }

  private struct FilledPage {
    var page: MarkdownPage
    var record: PageRecord
    var next: PageStart
    var isFinished: Bool
  }

  private func fill(_ start: PageStart, _ cancellation: Cancellation) throws -> FilledPage {
    let index = start.index
    let template = self.template(index)
    let regions = template.usableRegions
    var parts: [MarkdownPage.Part] = []
    var next = start
    next.index += 1
    next.blankPages = regions.isEmpty ? start.blankPages + 1 : 0
    var isFinished = false
    var record = PageRecord(searchedThrough: index)
    if next.blankPages > Self.mostIdleSteps { throw MarkdownPaginationError.noProgress(page: index) }
    for (i, placed) in regions.enumerated() {
      try cancellation.check()
      let following: MarkdownRegion?
      if i + 1 < regions.count {
        following = regions[i + 1].region
      } else {
        (following, record.searchedThrough) = try firstRegion(after: index, cancellation)
      }
      let fragment = flow.fill(placed.region, from: next.position, following: following, oversized: .force)
      next.idleRegions = fragment.end == next.position ? next.idleRegions + 1 : 0
      if next.idleRegions > Self.mostIdleSteps { throw MarkdownPaginationError.noProgress(page: index) }
      parts.append(MarkdownPage.Part(origin: placed.origin, fragment: fragment))
      next.position = fragment.end
      isFinished = fragment.isFinished
      if isFinished { break }
      let regionBreak = flow.regionBreak(at: next.position.text)
      if regionBreak != nil, regionBreak != flow.regionBreak(at: start.position.text) { break }
    }
    let fragments = parts.map(\.fragment)
    record.floats = fragments.flatMap(\.blockFrames).map(\.block).filter { flow.placement(of: $0) != .inline }
    record.forced = fragments.flatMap(\.forced).map {
      PageRecord.Forced(
        source: flow.blockSource($0.source), width: $0.neededSize.width, height: $0.neededSize.height)
    }
    record.relaxed = fragments.flatMap(\.relaxed).map {
      PageRecord.Relaxed(source: flow.blockSource($0.source), rule: $0.rule)
    }
    return FilledPage(
      page: MarkdownPage(index: index, size: template.size, parts: parts), record: record, next: next,
      isFinished: isFinished)
  }

  private func firstRegion(
    after index: Int, _ cancellation: Cancellation
  ) throws -> (region: MarkdownRegion?, searchedThrough: Int) {
    for next in (index + 1)...(index + Self.mostIdleSteps) {
      try cancellation.check()
      if let region = template(next).usableRegions.first { return (region.region, next) }
    }
    return (nil, index + Self.mostIdleSteps)
  }
}

extension MarkdownFlow {
  fileprivate func regionBreak(at cursor: TextCursor) -> Int? {
    guard cursor.isAtBlockStart else { return nil }
    for block in cursor.block..<count {
      if rules[block].breakBefore == .region { return block }
      if placement(of: block) == .inline { return nil }
    }
    return nil
  }
}

private final class RecentPages: @unchecked Sendable {
  private final class Box {
    let page: MarkdownPage
    init(_ page: MarkdownPage) { self.page = page }
  }

  private let pages = NSCache<NSNumber, Box>()

  init() { pages.countLimit = 32 }

  func page(_ index: Int) -> MarkdownPage? { pages.object(forKey: index as NSNumber)?.page }

  func keep(_ page: MarkdownPage) { pages.setObject(Box(page), forKey: page.index as NSNumber) }
}
