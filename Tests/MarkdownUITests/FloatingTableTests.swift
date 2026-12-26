import CoreGraphics
import Foundation
import MarkdownCore
import Testing

@testable import MarkdownUI

@Suite(.timeLimit(.minutes(1)))
struct FloatingTableTests {
  private static func table(_ name: String, rows: Int) -> String {
    "| \(name) | b |\n|---|---|" + (0..<rows).map { "\n| \(name)r\($0) | x |" }.joined()
  }

  private static func text(_ i: Int, lines: Int = 3) -> String {
    (0..<lines).map { "p\(i)l\($0)" }.joined(separator: "<br>")
  }

  private static func flow(
    _ blocks: [String], _ placement: Placement, span: Span = .column, turningAt turn: String? = nil
  ) -> MarkdownFlow {
    FlowTests.flow(blocks.joined(separator: "\n\n")) { block in
      var rule = BlockRule()
      if case .table = block.kind { (rule.placement, rule.span) = (placement, span) }
      if let turn, block.plainText().hasPrefix(turn) { rule.breakBefore = .region }
      return rule
    }
  }

  private static func region(_ height: CGFloat, columns: Int = 1) -> MarkdownRegion {
    MarkdownRegion(width: 300, height: height, columns: columns, gap: 20)
  }

  private static func offset(of text: String, in flow: MarkdownFlow) throws -> Int {
    let source = flow.document.source
    return source.utf16.distance(from: source.startIndex, to: try #require(source.range(of: text)).lowerBound)
  }

  @Test(arguments: [Placement.top(maximumLead: 2), .bottom(maximumLead: 2)], [Span.column, .all])
  func aTableIsPlacedWholeAtTheTopOrTheFoot(_ placement: Placement, _ span: Span) throws {
    let flow = Self.flow([Self.text(0), Self.text(1), Self.table("t", rows: 3), Self.text(2)], placement, span: span)
    let page = flow.fill(Self.region(400, columns: span == .all ? 2 : 1))
    #expect(page.isFinished && page.floats == [2])
    let table = try #require(page.blockFrames.first { $0.block == 2 })
    let others = page.blockFrames.filter { $0.block != 2 }.map(\.frame)
    #expect(table.column == (span == .all ? nil : 0) && table.frame.width == 300)
    if case .top = placement {
      #expect(others.allSatisfy { $0.minY >= table.frame.maxY })
    } else {
      #expect(others.allSatisfy { $0.maxY <= table.frame.minY })
    }
    #expect(page.bodyLineCount == 9)
  }

  @Test func aTableWithoutRoomWaitsForTheNextRegionAndTheTextGoesOn() {
    let flow = Self.flow(
      [Self.text(0), Self.table("t", rows: 4), Self.text(1), Self.text(2)], .top(maximumLead: 0))
    let first = flow.fill(Self.region(150))
    #expect(first.end.pending == [1] && first.floats.isEmpty)
    #expect(FlowTests.words(first.shownText) == ["p0l0", "p0l1", "p0l2", "p1l0", "p1l1", "p1l2"])
    let second = flow.fill(Self.region(400), from: first.end)
    #expect(second.isFinished && second.floats == [1] && FlowTests.words(second.shownText).last == "p2l2")
  }

  @Test(arguments: [Placement.top(maximumLead: 3), .bottom(maximumLead: 3)], [Span.column, .all])
  func aTableTallerThanAnyRegionStaysInTheTextAndIsBroken(_ placement: Placement, _ span: Span) {
    let blocks = [Self.text(0), Self.table("t", rows: 40), Self.text(1)]
    for height in [200, 320] as [CGFloat] {
      let pages = Pages(Self.flow(blocks, placement, span: span)) { _ in Self.region(height, columns: 2) }
      let inPlace = Pages(Self.flow(blocks, .inline, span: span)) { _ in Self.region(height, columns: 2) }
      #expect(pages.isOver && pages.fragments.count > 1)
      #expect(pages.fragments.map(\.lines) == inPlace.fragments.map(\.lines))
      #expect(pages.fragments.map(\.end) == inPlace.fragments.map(\.end))
      #expect(pages.fragments.allSatisfy { $0.floats.isEmpty && $0.forced.isEmpty })
      #expect(pages.fragments.flatMap(\.lines).contains { $0.isRepeated })
    }
  }

  @Test func aTableThatFitsOnlyTheNextRegionWaitsForIt() {
    let flow = Self.flow([Self.text(0), Self.table("t", rows: 10), Self.text(1)], .top(maximumLead: 3))
    let first = flow.fill(Self.region(150), following: Self.region(500))
    #expect(first.end.pending == [1] && first.shownText.last == "p1l2")
    let second = flow.fill(Self.region(500), from: first.end)
    #expect(second.isFinished && second.floats == [1])
    #expect(!flow.fill(Self.region(150)).shownText.filter { $0.hasPrefix("tr") }.isEmpty)
  }

  @Test func aTableIsShownOnceWhateverTheRegionsAfterIt() {
    let blocks = [Self.text(0, lines: 12), Self.text(1), Self.table("t", rows: 8), Self.text(2), Self.text(3)]
    for span in [Span.column, .all] {
      let flow = Self.flow(blocks, .top(maximumLead: 5), span: span)
      let ahead = Pages(flow) { Self.region($0 == 0 ? 330 : 100) }
      #expect(ahead.isOver && ahead.fragments[0].floats == [2])
      #expect(ahead.fragments.flatMap(\.shownText).filter { $0.hasPrefix("tr") }.count == 8)
    }
    let broken = Self.flow([Self.text(0), Self.table("t", rows: 12), Self.text(1)], .top(maximumLead: 0), span: .all)
    let pages = Pages(broken) { Self.region($0 == 0 ? 180 : ($0 == 1 ? 180 : 600), columns: 2) }
    #expect(pages.isOver && pages.fragments.allSatisfy { $0.floats.isEmpty })
    let frames = pages.fragments.flatMap(\.blockFrames).filter { $0.block == 1 }
    #expect(frames.count > 1, "\(frames)")
    #expect(frames.allSatisfy { $0.column == nil && $0.frame.width == 300 })
    #expect(
      pages.fragments.flatMap(\.shownText).filter { $0.hasPrefix("tr") } == (0..<12).map { "tr\($0)" })
  }

  @Test func aStayingTableIsCountedInTheLeadOfAFigureBelowIt() {
    let blocks = [Self.text(0), Self.table("t", rows: 40), "![](small.png)", Self.text(1)]
    for (lead, count) in [(1, 0), (2, 1)] {
      let flow = Self.flow(blocks, .top(maximumLead: 9))
      let withFigure = FlowTests.flow(flow.document.source) { block in
        var rule = BlockRule()
        if case .table = block.kind { rule.placement = .top(maximumLead: 9) }
        if block.onlyImage != nil { rule.placement = .top(maximumLead: lead) }
        return rule
      }
      #expect(withFigure.fill(Self.region(300)).images.count == count)
    }
  }

  @Test(arguments: [3, 40]) func aPageIsTurnedOnlyBelowATableThatStays(_ rows: Int) async throws {
    let flow = Self.flow(
      [Self.text(0), Self.table("t", rows: rows), "turned", "last"], .top(maximumLead: 0), turningAt: "turned")
    let paginator = MarkdownPaginator(flow) { _ in
      PaginatorTests.template(PaginatorTests.region(90), PaginatorTests.region(200), PaginatorTests.region(200))
    }
    let pages = try await paginator.allPages()
    let turned = try #require(pages.firstIndex { $0.parts.flatMap(\.fragment.shownText).contains("turned") })
    #expect(turned > 0)
    let rowsBefore = pages[..<turned].flatMap(\.parts).flatMap(\.fragment.shownText).filter { $0.hasPrefix("tr") }
    #expect(rowsBefore.count == (rows == 40 ? 40 : 0))
    if rows == 40 { #expect(pages[0].parts.count == 3) }
  }

  @Test(arguments: [3, 40]) func theCellsAreFoundOnTheirPagesAndCopiedInOrder(_ rows: Int) async throws {
    let blocks = [Self.text(0, lines: 6), Self.text(1), Self.table("t", rows: rows), Self.text(2, lines: 9)]
    let flow = Self.flow(blocks, .top(maximumLead: 2))
    let paginator = MarkdownPaginator(flow) { _ in PaginatorTests.template(PaginatorTests.region(220)) }
    let pages = try await paginator.allPages()
    for row in 0..<rows {
      let offset = try Self.offset(of: "tr\(row) ", in: flow)
      let shown = pages.indices.filter { page in
        pages[page].parts.contains { $0.fragment.shownText.contains("tr\(row)") }
      }
      #expect(shown.count == 1)
      let found = try await paginator.page(containing: offset)
      #expect(found == shown.first)
      #expect(pages.indices.filter { pages[$0].parts.contains { $0.fragment.shows(offset) } } == shown)
      let page = pages[try #require(shown.first)]
      let rect = try #require(page.selectionRects(offset..<offset + 2).first { !$0.isRepeated }).rect
      let hit = page.hit(CGPoint(x: rect.minX + 1, y: rect.midY))
      #expect(hit == .text(offset: offset))
    }
    let lazily = MarkdownPaginator(flow) { _ in PaginatorTests.template(PaginatorTests.region(220)) }
    let last = try Self.offset(of: "tr\(rows - 1) ", in: flow)
    let found = try await lazily.page(containing: last)
    let expected = try await paginator.page(containing: last)
    #expect(found == expected)
  }
}
