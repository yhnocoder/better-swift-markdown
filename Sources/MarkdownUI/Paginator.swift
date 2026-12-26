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

  public init(heading: MarkdownHeading, page: Int) {
    self.heading = heading
    self.page = page
  }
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
  static let mostIdlePages = 100

  public let flow: MarkdownFlow
  let template: @Sendable (Int) -> PageTemplate
  let queue = LayoutQueue()
  private let state = Mutex(Pagination())
  private let recent = RecentPages()
  let known: Mutex<[MarkdownPosition: [KnownPage]]>

  public convenience init(_ flow: MarkdownFlow, template: @escaping @Sendable (Int) -> PageTemplate) {
    self.init(flow, known: [:], template: template)
  }

  private init(
    _ flow: MarkdownFlow, known: [MarkdownPosition: [KnownPage]], template: @escaping @Sendable (Int) -> PageTemplate
  ) {
    self.flow = flow
    self.known = Mutex(known)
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

  public func page(at index: Int) async throws -> MarkdownPage? { try await read(page: index) { $0 } }

  func read<Result: Sendable>(
    page index: Int, _ work: @escaping @Sendable (MarkdownPage) throws -> Result
  ) async throws -> Result? {
    guard index >= 0 else { return nil }
    return try await layingOut { cancellation in
      guard let start = self.state.withLock({ index < $0.records.count ? $0.boundaries[index] : nil }) else {
        return nil
      }
      guard self.flow.holds(start) else {
        self.goBack(to: index - 1)
        return nil
      }
      if let page = self.recent.page(index) { return .found(try work(page)) }
      let page = try self.fill(index, from: start, cancellation).page
      self.recent.keep(page)
      return .found(try work(page))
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

  private func goBack(to page: Int) {
    known.withLock { $0 = [:] }
    state.withLock { $0.goBack(to: page) }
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
    let (index, start, idlePages, isFinished) = state.withLock {
      ($0.records.count, $0.boundaries[$0.records.count], $0.idlePages, $0.isFinished)
    }
    if isFinished { return false }
    let isStuck = { (page: KnownPage) in
      !page.isFinished && page.end == start && idlePages >= Self.mostIdlePages
    }
    if let page = try knownPage(index, from: start, cancellation) {
      if isStuck(page) { throw MarkdownPaginationError.noProgress(page: index) }
      return add(page)
    }
    guard flow.holds(start) else {
      goBack(to: index - 1)
      return true
    }
    let filled = try fill(index, from: start, cancellation)
    if isStuck(filled.known) { throw MarkdownPaginationError.noProgress(page: index) }
    recent.keep(filled.page)
    return add(filled.known)
  }

  func knownPage(
    _ index: Int, from start: MarkdownPosition, _ cancellation: Cancellation
  ) throws -> KnownPage? {
    guard
      var page = try known.withLock({ $0[start] })?.first(where: { try hasSameRegions($0, at: index, cancellation) })
    else {
      return nil
    }
    page.record.searchedThrough += index - page.index
    return page
  }

  private func add(_ page: KnownPage) -> Bool {
    state.withLock { $0.add(page.record, endingAt: page.end, isFinished: page.isFinished) }
    return true
  }

  private func hasSameRegions(_ page: KnownPage, at index: Int, _ cancellation: Cancellation) throws -> Bool {
    if page.index == index { return true }
    let regions = { (page: Int) in self.template(page).usableRegions.map(\.region) }
    guard regions(page.index) == regions(index) else { return false }
    return try (0...page.record.searchedThrough - page.index).dropFirst().allSatisfy { ahead in
      try cancellation.check()
      return regions(page.index + ahead).first == regions(index + ahead).first
    }
  }

  public func updating(to flow: MarkdownFlow) -> MarkdownPaginator {
    let laidOut = pagination
    let pages = laidOut.records.indices.map { i in
      KnownPage(
        index: i, start: laidOut.boundaries[i], end: laidOut.boundaries[i + 1], record: laidOut.records[i],
        isFinished: laidOut.isFinished && i == laidOut.records.count - 1)
    }
    let moves = BlockMoves(from: self.flow, to: flow)
    let known = (pages + pagesAhead(of: laidOut)).compactMap { $0.moved(by: moves) }
    return MarkdownPaginator(flow, known: Dictionary(grouping: known, by: \.start), template: template)
  }

  private func pagesAhead(of laidOut: Pagination) -> [KnownPage] {
    guard !laidOut.isFinished, let end = laidOut.boundaries.last else { return [] }
    return known.withLock { $0.values.flatMap(\.self) }.filter { page in
      let isLaidOut = page.index < laidOut.records.count && laidOut.boundaries[page.index] == page.start
      return !isLaidOut && !page.start.text.isBefore(end.text)
    }
  }

  private func fill(
    _ index: Int, from start: MarkdownPosition, _ cancellation: Cancellation
  ) throws -> (page: MarkdownPage, known: KnownPage) {
    let template = self.template(index)
    let regions = template.usableRegions
    let reader = FlowReader(flow)
    var parts: [MarkdownPage.Part] = []
    var end = start
    var isFinished = false
    var searchedThrough = index
    reader.reach(start.text.block)
    var hasText = false
    for (i, placed) in regions.enumerated() {
      try cancellation.check()
      let following: MarkdownRegion?
      if i + 1 < regions.count {
        following = regions[i + 1].region
      } else {
        (following, searchedThrough) = try firstRegion(after: index, cancellation)
      }
      reader.enter(placed.region, following: following ?? placed.region, from: end)
      if hasText, reader.turnsPage(at: end.text) { break }
      let filling = RegionFilling(
        flow: reader, region: placed.region, following: following ?? placed.region, floats: .place, oversized: .force)
      let fragment = filling.fill(from: end, minimumStartLines: 0)
      parts.append(MarkdownPage.Part(origin: placed.origin, fragment: fragment))
      end = fragment.end
      isFinished = fragment.isFinished
      if isFinished { break }
      hasText = hasText || fragment.hasText
    }
    let fragments = parts.map(\.fragment)
    let record = PageRecord(
      floats: fragments.flatMap(\.floats),
      forced: fragments.flatMap(\.forced).map {
        PageRecord.Forced(
          source: flow.blockSource($0.source), width: $0.neededSize.width, height: $0.neededSize.height)
      },
      relaxed: fragments.flatMap(\.relaxed).map {
        PageRecord.Relaxed(source: flow.blockSource($0.source), rule: $0.rule)
      },
      farthest: reader.farthest, searchedThrough: searchedThrough)
    return (
      MarkdownPage(index: index, size: template.size, parts: parts),
      KnownPage(index: index, start: start, end: end, record: record, isFinished: isFinished)
    )
  }

  private func firstRegion(
    after index: Int, _ cancellation: Cancellation
  ) throws -> (region: MarkdownRegion?, searchedThrough: Int) {
    for next in (index + 1)...(index + Self.mostIdlePages) {
      try cancellation.check()
      if let region = template(next).usableRegions.first { return (region.region, next) }
    }
    return (nil, index + Self.mostIdlePages)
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
