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

  @Test(arguments: [["small.png", "wide.png"], ["wide.png", "small.png"]])
  func theSizeAskedForHoldsEveryImageOfATableRow(_ names: [String]) throws {
    var options = FlowOptions()
    options.minimumScales.image = 1
    let images = names.map { $0 == "wide.png" ? "![](\($0)){width=30%}" : "![](\($0))" }.joined(separator: " | ")
    let flow = FlowTests.flow("| a | b |\n|---|---|\n| \(images) |", options)
    let natural = flow.fill(region(400, 600)).images.map(\.frame.size)
    #expect(natural.count == 2 && natural[0] != natural[1])
    let least = try #require(natural.map(\.height).min())
    guard case .oversized(let item) = flow.fill(region(400, least + 5)).endReason else {
      Issue.record("not oversized")
      return
    }
    let enough = Pages(flow, atMost: 3) { _ in region(400, item.neededSize.height + 0.01) }
    #expect(enough.isOver && enough.fragments.flatMap(\.images).map(\.frame.size) == natural)
    #expect(enough.fragments.flatMap(\.forced).isEmpty)
  }

  @Test(arguments: [Span.column, .all]) func onlyAnEmptyRegionReportsWhatIsTooLarge(_ span: Span) {
    var options = FlowOptions()
    options.minimumScales.image = 1
    let flow = FlowTests.flow("![](tall.png)\n\n![](small.png)", options) { block in
      var rule = BlockRule()
      if block.range.lowerBound > 0 { (rule.placement, rule.span) = (.bottom(maximumLead: 2), span) }
      return rule
    }
    let short = region(300, 60)
    let first = flow.fill(short)
    #expect(first.images.count == 1 && first.endReason == .regionFull)
    let second = flow.fill(short, from: first.end)
    guard case .oversized = second.endReason else {
      Issue.record("\(second.endReason)")
      return
    }
    #expect(second.isEmpty && second.end == first.end)
  }

  private enum Spans: CaseIterable {
    case everything, heading, body
    func holds(_ block: MDBlock) -> Bool {
      let isHeading = if case .heading = block.kind { true } else { false }
      return self == .everything || (self == .heading) == isHeading
    }
  }

  private func section(_ source: String, _ spans: Spans, _ keep: KeepRules = KeepRules()) -> MarkdownFlow {
    FlowTests.flow(source, FlowOptions(keep: keep)) { block in
      var rule = BlockRule()
      if block.range.lowerBound > 0, spans.holds(block) { rule.span = .all }
      return rule
    }
  }

  @Test(arguments: Spans.allCases) private func linesBelowAHeadingAreCountedAcrossBlocks(_ spans: Spans) throws {
    let flow = section("one\n\n## head\n\nb1\n\nb2\n\nb3", spans)
    let tall = region(400, 600)
    let bottoms = flow.fill(tall).lines.map(\.frame.maxY)
    let afterOne = flow.fill(region(400, bottoms[2] + 2), following: tall)
    #expect(afterOne.shownText == ["one"] && afterOne.relaxed.isEmpty)
    #expect(afterOne.breakPlaces().map(\.y) == [afterOne.lines[0].frame.maxY])
    let afterTwo = flow.fill(region(400, bottoms[3] + 2), following: tall)
    #expect(afterTwo.shownText == ["one", "head", "b1", "b2"] && afterTwo.relaxed.isEmpty)
    #expect(afterTwo.breakPlaces().map(\.y) == [0, 3].map { afterTwo.lines[$0].frame.maxY })
    let start = try #require(flow.fill(tall, from: afterOne.end).lines.dropFirst().first).frame.maxY
    let given = flow.fill(region(400, start + 2), from: afterOne.end, following: tall)
    #expect(given.shownText == ["head", "b1"] && given.relaxed.map(\.rule) == [.headingWithBody])
    #expect(given.breakPlaces().isEmpty)
  }

  @Test(arguments: Spans.allCases) private func aHeadingThatNeedsNoLinesStaysWhereItFits(_ spans: Spans) {
    let flow = section("one\n\n## head\n\nbody", spans, KeepRules(linesAfterHeading: 0))
    let tall = region(400, 600)
    let bottoms = flow.fill(tall).lines.map(\.frame.maxY)
    let page = flow.fill(region(400, bottoms[1] + 2), following: tall)
    #expect(page.shownText == ["one", "head"] && page.relaxed.isEmpty)
    #expect(page.breakPlaces().map(\.y) == page.lines.map(\.frame.maxY))
  }

  @Test func aShortSectionMayEndAtTheFoot() {
    let flow = section("one\n\n## head\n\nb1\n\n## next\n\nb2\n\nb3", .everything)
    let tall = region(400, 600)
    let bottoms = flow.fill(tall).lines.map(\.frame.maxY)
    let page = flow.fill(region(400, bottoms[2] + 2), following: tall)
    #expect(page.shownText == ["one", "head", "b1"] && page.relaxed.isEmpty)
    #expect(page.breakPlaces().last?.y == page.lines.last?.frame.maxY)
    let withNext = flow.fill(region(400, bottoms[4] + 2), following: tall)
    #expect(withNext.shownText == ["one", "head", "b1"] && withNext.relaxed.isEmpty)
  }

  @Test(arguments: [true, false]) func aBlockKeptWithNextMovesOnWithASpanningBlock(_ isSpanning: Bool) {
    let flow = FlowTests.flow("one\n\nas follows\n\nwide") { block in
      var rule = BlockRule()
      if block.range.lowerBound == 5 { (rule.keepWithNext, rule.span) = (true, isSpanning ? .all : .column) }
      if block.range.lowerBound > 5 { rule.span = .all }
      return rule
    }
    let tall = region(400, 600)
    let bottoms = flow.fill(tall).lines.map(\.frame.maxY)
    let page = flow.fill(region(400, bottoms[1] + 2), following: tall)
    #expect(page.shownText == ["one"] && page.relaxed.isEmpty)
  }

  @Test(
    arguments: [
      Placement.inline, .top(maximumLead: 2), .top(maximumLead: 0), .bottom(maximumLead: 2),
      .wrap(side: .left, width: 60, spacing: 5),
    ], [Span.column, .all])
  func aBreakBeforeAFigureBreaksTheTextWhereverTheFigureGoes(_ placement: Placement, _ span: Span) throws {
    for kind in [Break.region, .column] {
      let flow = FlowTests.flow("one\n\n![](small.png)\n\ntwo\n\nthree") { block in
        var rule = BlockRule()
        if block.onlyImage != nil { (rule.placement, rule.span, rule.breakBefore) = (placement, span, kind) }
        return rule
      }
      var region = region(400, 300, columns: 2)
      region.balance = .never
      let pages = Pages(flow, atMost: 5) { _ in region }
      #expect(pages.isOver && pages.fragments.flatMap(\.images).count == 1)
      let place = { (block: Int) -> [Int]? in
        for (i, page) in pages.fragments.enumerated() {
          if let line = page.lines.first(where: { $0.block == block }) { return [i, line.column ?? -1] }
        }
        return nil
      }
      let isInline = if case .top = placement { false } else if case .bottom = placement { false } else { span == .all }
      let next =
        switch kind {
        case .region: [1, 0]
        default: isInline ? [0, 0] : [0, 1]
        }
      #expect(place(0) == [0, 0] && place(2) == next && place(3) == next, "\(kind)")
      if kind == .region { #expect(try #require(place(1))[0] == 1) }
    }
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

  @Test(arguments: 1...12, [false, true])
  func breakPlacesAgreeWithWhereTheLayoutBreaks(_ seed: Int, _ hasSpanningBlocks: Bool) {
    var random = SeededNumbers(seed)
    let source = (0..<14).map { i in
      i % 4 == 0
        ? "## h\(i)" : (0..<Int.random(in: 1...9, using: &random)).map { "l\(i)x\($0)" }.joined(separator: "<br>")
    }.joined(separator: "\n\n")
    let flow = FlowTests.flow(source) { block in
      var rule = BlockRule()
      if hasSpanningBlocks, (block.range.lowerBound * 7 + seed) % 3 == 0 { rule.span = .all }
      return rule
    }
    let regions = (0..<200).map { _ in FlowTests.randomRegion(&random) }
    for page in Pages(flow, region: { regions[$0] }).fragments where page.forced.isEmpty {
      guard let last = page.lines.last(where: { !$0.isRepeated }) else { continue }
      let isKept = !page.relaxed.contains { $0.source == last.source }
      #expect(page.breakPlaces().contains { $0.source == last.source.upperBound } == isKept)
    }
  }
}
