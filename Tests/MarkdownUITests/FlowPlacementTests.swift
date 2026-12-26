import CoreGraphics
import MarkdownCore
import Testing

@testable import MarkdownUI

@Suite(.timeLimit(.minutes(1)))
struct FlowPlacementTests {
  private func region(
    _ width: CGFloat, _ height: CGFloat, columns: Int = 1, without exclusions: [CGRect] = []
  ) -> MarkdownRegion {
    var region = MarkdownRegion(width: width, height: height, columns: columns, gap: 20)
    region.exclusions = exclusions
    return region
  }

  private func atTheFoot(_ source: String, lead: Int, span: Span = .column) -> MarkdownFlow {
    FlowTests.flow(source) { block in
      var rule = BlockRule()
      if block.onlyImage != nil { (rule.placement, rule.span) = (.bottom(maximumLead: lead), span) }
      return rule
    }
  }

  private func spanning(_ source: String, _ options: FlowOptions = FlowOptions()) -> MarkdownFlow {
    FlowTests.flow(source, options) { block in
      var rule = BlockRule()
      if block.range.lowerBound > 0 { rule.span = .all }
      return rule
    }
  }

  @Test(arguments: [Span.column, .all], [0, 2])
  func aFigureAtTheFootStandsAboveWhatCoversIt(_ span: Span, _ lead: Int) throws {
    let footer = CGRect(x: 0, y: 390, width: 300, height: 10)
    let flow = atTheFoot("one\n\n![](small.png)\n\n" + FlowTests.prose, lead: lead, span: span)
    let covered = region(300, 400, without: [footer])
    let pages = Pages(flow, atMost: 20) { _ in covered }
    #expect(pages.isOver && pages.fragments.flatMap(\.images).count == 1)
    for page in pages.fragments {
      for figure in page.images.map(\.frame) {
        #expect(figure.minY >= 0 && figure.maxY <= footer.minY + 0.01)
        let text = page.lines.filter { $0.block != 1 }.map(\.frame)
        #expect(text.allSatisfy { !$0.insetBy(dx: 0, dy: 0.01).intersects(figure) })
      }
    }
    let last = atTheFoot("one\n\n![](small.png)", lead: 0, span: span)
    let ends = Pages(last, atMost: 5) { _ in covered }
    #expect(ends.isOver && ends.fragments.flatMap(\.images).count == 1)
  }

  @Test(arguments: [Span.column, .all]) func aFigureAtTheFootOfAnEndlessRegionFollowsTheText(_ span: Span) throws {
    let flow = atTheFoot("one\n\n![](small.png)", lead: 2, span: span)
    let height = try #require(flow.fill(region(300, .infinity)).images.first).frame.height
    let holes = [CGRect(x: 0, y: 0, width: 40, height: 5), CGRect(x: 0, y: 60, width: 300, height: 30)]
    for holes in [[], [holes[0]], holes] {
      let page = flow.fill(region(300, .infinity, without: holes))
      let figure = try #require(page.images.first).frame
      let text = try #require(page.lines.first).frame
      #expect(page.isFinished && page.usedHeight.isFinite && figure.maxY <= page.usedHeight + 0.01)
      #expect(figure.minY >= text.maxY && figure.height == height)
      #expect(holes.allSatisfy { !$0.insetBy(dx: 0, dy: 0.01).intersects(figure) })
    }
  }

  @Test func anImageInATableCellIsNotShrunkBelowItsMinimum() throws {
    var options = FlowOptions()
    options.minimumScales.image = 1
    let flow = FlowTests.flow("| a |\n|---|\n| ![](small.png) |", options)
    let natural = try #require(flow.fill(region(300, 600)).images.first).frame.size
    let short = region(300, natural.height + 5)
    let pages = Pages(flow, atMost: 5, oversized: .stop) { _ in short }.fragments
    #expect(pages.allSatisfy { $0.images.isEmpty })
    guard case .oversized(let item) = pages.last?.endReason, let end = pages.last?.end else {
      Issue.record("not oversized")
      return
    }
    #expect(end == .start)
    let enough = Pages(flow, atMost: 3) { _ in region(item.neededSize.width + 0.01, item.neededSize.height + 0.01) }
    #expect(enough.isOver && enough.fragments.flatMap(\.images).map(\.frame.size) == [natural])
    #expect(enough.fragments.flatMap(\.forced).isEmpty)
    let forced = Pages(flow, atMost: 5) { _ in short }
    #expect(forced.isOver && forced.fragments.flatMap(\.forced).count == 1)
  }

  @Test(arguments: [10, 45] as [CGFloat]) func aRepeatedHeaderAvoidsExclusions(_ covered: CGFloat) throws {
    let rows = (0..<12).map { "| r\($0) | x |\n" }.joined()
    let flow = FlowTests.flow("| h1 | h2 |\n|---|---|\n" + rows)
    let hole = CGRect(x: 0, y: 0, width: 300, height: covered)
    let first = flow.fill(region(300, 120))
    let plain = flow.fill(region(300, 120), from: first.end)
    let header = try #require(plain.lines.first)
    #expect(header.isRepeated)
    let page = flow.fill(region(300, 160, without: [hole]), from: first.end)
    #expect(page.lines.first?.isRepeated == true)
    #expect(page.lines.allSatisfy { $0.frame.minY >= hole.maxY - 0.01 && $0.frame.maxY <= 160 })
    let row = try #require(plain.lines.dropFirst().first).frame.height
    let tight = flow.fill(region(300, covered + row + 6, without: [hole]), from: first.end)
    #expect(tight.lines.map(\.isRepeated) == [false] && (tight.lines.first?.frame.minY ?? 0) >= covered - 0.01)
  }

  @Test(arguments: ["```\none\n```", "> ```\n> one\n> ```", "- a\n\n  ```\n  one\n  ```"])
  func theSizeAskedForHoldsTheWholeBlock(_ source: String) {
    let flow = FlowTests.flow(source)
    var at = MarkdownPosition.start
    var height: CGFloat = 5
    for _ in 0..<6 {
      let page = flow.fill(region(300, height), from: at)
      if page.isFinished { break }
      if case .oversized(let item) = page.endReason {
        let forced = flow.fill(region(300, height), from: at, oversized: .force)
        #expect(abs(forced.usedHeight - item.neededSize.height) < 0.01)
        #expect(item.neededSize.height > height)
        height = item.neededSize.height + 0.01
        #expect(!flow.fill(region(300, height), from: at).isEmpty)
      } else {
        at = page.end
      }
    }
    #expect(flow.fill(region(300, height), from: at).isFinished)
  }

  @Test func aSpanningHeadingIsNotLeftAloneAtTheFoot() throws {
    let flow = spanning("one\n\n## head\n\na<br>b<br>c<br>d")
    let whole = flow.fill(region(400, 600, columns: 2))
    let heading = try #require(whole.lines.first { $0.block == 1 }).frame
    let body = try #require(whole.lines.first { $0.block == 2 }).frame
    let short = region(400, (heading.maxY + body.maxY) / 2, columns: 2)
    let page = flow.fill(short, following: region(400, 600, columns: 2))
    #expect(page.shownText == ["one"] && page.endReason == .regionFull && page.relaxed.isEmpty)
    let next = flow.fill(region(400, 600, columns: 2), from: page.end)
    #expect(next.isFinished && next.shownText.first == "head")
    let alone = flow.fill(short, from: page.end, oversized: .force)
    #expect(alone.shownText.first == "head")
    let tiny = region(400, heading.height + 2, columns: 2)
    let given = flow.fill(tiny, from: page.end, oversized: .force)
    #expect(given.shownText == ["head"] && given.relaxed.map(\.rule) == [.headingWithBody])
  }

  @Test(arguments: ["one", "one\n\n# over"]) func aHeadingIsNotLeftAloneAboveASpanningBlock(_ start: String) throws {
    let flow = FlowTests.flow(start + "\n\n## head\n\n| a |\n|---|\n| x |\n| y |") { block in
      var rule = BlockRule()
      if case .table = block.kind { rule.span = .all }
      return rule
    }
    let tall = region(400, 600)
    let whole = flow.fill(tall)
    let table = try #require(whole.lines.first { $0.source.lowerBound >= start.utf16.count + 10 }).frame
    let page = flow.fill(region(400, table.minY + 5), following: tall)
    #expect(page.shownText == ["one"] && page.endReason == .regionFull && page.relaxed.isEmpty)
    #expect(page.usedHeight < table.minY)
    let next = flow.fill(tall, from: page.end)
    #expect(next.isFinished && (page.shownText + next.shownText) == whole.shownText)
    let heading = try #require(next.lines.first { $0.source.lowerBound >= start.utf16.count + 2 }).frame
    let given = flow.fill(region(400, heading.maxY + 5), from: page.end, following: tall)
    #expect(given.relaxed.map(\.rule) == [.headingWithBody] && !given.isEmpty)
  }

  @Test func theEndOfARegionIsABreakPlaceOnlyIfTheRulesAreKept() throws {
    let flow = FlowTests.flow("## head\n\na<br>b<br>c<br>d<br>e")
    let whole = flow.fill(region(300, 600))
    let headingOnly = flow.fill(region(300, whole.lines[0].frame.maxY + 1))
    #expect(headingOnly.relaxed.map(\.rule) == [.headingWithBody] && headingOnly.breakPlaces().isEmpty)
    let two = flow.fill(region(300, whole.lines[3].frame.minY + 1))
    #expect(two.relaxed.isEmpty && two.breakPlaces().map(\.source) == [two.lines.last?.source.upperBound])
    #expect(whole.breakPlaces().last?.source == whole.lines.last?.source.upperBound)
  }

  @Test func aSpanningHeadingIsNoBreakPlaceBeforeItsBody() throws {
    let flow = FlowTests.flow("## head\n\na<br>b<br>c<br>d") { block in
      var rule = BlockRule()
      if case .heading = block.kind { rule.span = .all }
      return rule
    }
    let page = flow.fill(region(300, 600))
    #expect(page.isFinished && page.breakPlaces().map(\.y) == [2, 4].map { page.lines[$0].frame.maxY })
  }

  @Test(arguments: 1...12) func breakPlacesAgreeWithWhereTheLayoutBreaks(_ seed: Int) {
    var random = SeededNumbers(seed)
    let source = (0..<14).map { i in
      i % 4 == 0
        ? "## h\(i)" : (0..<Int.random(in: 1...9, using: &random)).map { "l\(i)x\($0)" }.joined(separator: "<br>")
    }.joined(separator: "\n\n")
    let flow = FlowTests.flow(source)
    let regions = (0..<200).map { _ in FlowTests.randomRegion(&random) }
    for page in Pages(flow, region: { regions[$0] }).fragments where page.forced.isEmpty {
      guard let last = page.lines.last(where: { !$0.isRepeated }) else { continue }
      let isKept = !page.relaxed.contains { $0.source == last.source }
      #expect(page.breakPlaces().contains { $0.source == last.source.upperBound } == isKept)
    }
  }
}
