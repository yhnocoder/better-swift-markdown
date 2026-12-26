import CoreGraphics
import CoreText
import Foundation
import MarkdownCore
import Testing

@testable import MarkdownUI

@Suite(.timeLimit(.minutes(1)))
struct FlowEdgeTests {
  private static let mixed =
    BaselineDocument.all.map(\.source).joined(separator: "\n\n")

  private func region(_ width: CGFloat, _ height: CGFloat, columns: Int = 1) -> MarkdownRegion {
    MarkdownRegion(width: width, height: height, columns: columns, gap: 20)
  }

  private func complete(_ fragments: [MarkdownFragment], _ flow: MarkdownFlow) {
    let whole = Pages(flow) { _ in region(400, .infinity) }.fragments
    #expect(fragments.last?.isFinished == true)
    #expect(
      FlowTests.words(fragments.flatMap(\.shownText)).joined() == FlowTests.words(whole.flatMap(\.shownText)).joined())
    #expect(fragments.flatMap(\.shownFigures).sorted() == whole.flatMap(\.shownFigures).sorted())
  }

  @Test func columnsOfDifferentWidthsContinueOneParagraph() {
    let flow = FlowTests.flow(FlowTests.prose)
    let uneven = MarkdownRegion(columns: [.init(x: 0, width: 140), .init(x: 160, width: 300)], height: 120)
    let pages = Pages(flow) { _ in uneven }.fragments
    complete(pages, flow)
    for page in pages {
      for line in page.lines {
        let column = uneven.columns[line.column ?? 0]
        #expect(line.frame.minX >= column.x - 1 && line.frame.maxX <= column.x + column.width + 14)
      }
    }
  }

  @Test func whatFitsOnlyInTheNextRegionIsLeftToIt() {
    let flow = FlowTests.flow("one\n\n![](small.png)")
    let narrow = region(300, 30)
    let wide = region(600, 800)
    let first = flow.fill(narrow, following: wide)
    #expect(first.endReason == .regionFull && first.lines.count == 1)
    let second = flow.fill(wide, from: first.end)
    #expect(second.isFinished && second.images.count == 1)
    let nothing = flow.fill(region(300, 10), from: first.end, following: wide)
    #expect(nothing.isEmpty && nothing.endReason == .regionFull && nothing.end == first.end)
  }

  @Test func aBreakWhereAColumnAlreadyStartsIsNotRepeated() {
    let source = "a<br>b<br>c\n\nd"
    let flow = FlowTests.flow(source) { block in
      var rule = BlockRule()
      if block.range.lowerBound > 0 { rule.breakBefore = .column }
      return rule
    }
    let height = flow.fill(region(200, .infinity)).usedHeight
    let page = flow.fill(region(200, height + 1, columns: 3))
    #expect(page.isFinished && page.lines.map(\.column) == [0, 0, 0, 1])
  }

  @Test func aListContinuesAtTheSameTopInEveryColumn() {
    let items = (0..<12).map { "- item \($0)\n  - inner \($0)" }.joined(separator: "\n")
    let page = FlowTests.flow(items).fill(region(200, 150, columns: 3))
    let tops = (0..<3).compactMap { c in page.lines.first { $0.column == c }?.frame.minY }
    #expect(tops.count == 3 && tops.allSatisfy { abs($0 - tops[0]) < 0.01 })
  }

  @Test func aCaptionPrefixIsShownButNeverCopiedOrFound() throws {
    let source = "![](small.png \"The caption\")"
    let flow = FlowTests.flow(source) { _ in
      var rule = BlockRule()
      rule.captionPrefix = CaptionPrefix("Fig. 1 ", weight: 700)
      return rule
    }
    let page = flow.fill(region(400, 600))
    var captions: [Int] = []
    page.items.forEach(in: LocalSpace()) { item, _ in
      if case .figure(let box, _) = item, let caption = box.caption {
        captions.append(caption.lines.reduce(0) { $0 + CTLineGetStringRange($1.line).length })
      }
    }
    #expect(captions == ["Fig. 1 The caption".count])
    #expect(!MarkdownEditing.copy(0..<(source as NSString).length, in: flow.document).contains("Fig. 1"))
  }

  @Test func imagesKeepTheirLimits() throws {
    let limited = FlowTests.flow("![](small.png)") { _ in
      var rule = BlockRule()
      rule.maximumSize = CGSize(width: 40, height: 1_000)
      return rule
    }
    let small = try #require(limited.fill(region(400, 600)).images.first).frame.size
    #expect(abs(small.width - 40) < 0.01)
    let natural = try #require(FlowTests.flow("![](small.png)").fill(region(400, 600)).images.first).frame.size
    #expect(abs(small.width / small.height - natural.width / natural.height) < 0.01)
    let unshrinkable = FlowTests.flow("![](small.png)") { _ in
      var rule = BlockRule()
      rule.minimumScale = 1
      return rule
    }
    let short = region(400, natural.height * 0.8)
    #expect(FlowTests.flow("![](small.png)").fill(short).images.count == 1)
    guard case .oversized = unshrinkable.fill(short).endReason else { return #expect(Bool(false)) }
  }

  @Test func oneBlockCanHaveItsOwnParagraphStyle() {
    let flow = FlowTests.flow("one\n\ntwo") { block in
      var rule = BlockRule()
      if block.range.lowerBound > 0 {
        var style = ParagraphStyle()
        style.firstLineIndentEms = 2
        rule.paragraph = style
      }
      return rule
    }
    let lines = flow.fill(region(400, 600)).lines
    #expect(lines[0].frame.minX == 0 && lines[1].frame.minX > 20)
  }

  @Test func textGoesAroundAnExclusion() {
    var region = region(400, 300)
    let hole = CGRect(x: 250, y: 60, width: 150, height: 80)
    region.exclusions = [hole]
    let flow = FlowTests.flow(FlowTests.prose)
    let page = flow.fill(region)
    let beside = page.lines.filter { $0.frame.maxY > hole.minY && $0.frame.minY < hole.maxY }
    #expect(!beside.isEmpty && beside.allSatisfy { $0.frame.maxX <= hole.minX + 14 })
    #expect(page.lines.contains { $0.frame.minY >= hole.maxY && $0.frame.maxX > hole.minX + 14 })
    complete(Pages(flow) { _ in region }.fragments, flow)
  }

  @Test func aFloatWithNoRoomBesideAnExclusionSaysHowLargeItIs() throws {
    let flow = FlowTests.flow("one\n\n![](small.png)") { block in
      var rule = BlockRule()
      if block.range.lowerBound > 0 { rule.placement = .top(maximumLead: 3) }
      return rule
    }
    var region = region(300, 200)
    region.exclusions = [CGRect(x: 100, y: 0, width: 50, height: 195)]
    let page = flow.fill(region)
    let waiting = try #require(page.waitingFloats.first)
    #expect(page.images.isEmpty && waiting.neededSize.width > 0 && waiting.neededSize.height > 0)
  }

  private func image(_ placement: Placement) -> @Sendable (MDBlock) -> BlockRule {
    { block in
      var rule = BlockRule()
      if block.onlyImage != nil { rule.placement = placement }
      return rule
    }
  }

  @Test func aFigureLeftForTheFootAfterTheTextIsInsideTheRegion() throws {
    let flow = FlowTests.flow("one\n\n![](small.png)", rule: image(.bottom(maximumLead: 0)))
    let region = region(300, 400)
    let first = flow.fill(region)
    #expect(first.images.isEmpty && !first.isFinished)
    let second = flow.fill(region, from: first.end)
    let figure = try #require(second.images.first).frame
    #expect(second.isFinished && second.images.count == 1)
    #expect(figure.minY >= 0 && figure.maxY <= second.usedHeight + 0.01 && second.usedHeight <= region.height)
  }

  @Test func aRegionCoveredByAnExclusionDoesNotRepeatForever() {
    let flow = FlowTests.flow("one\n\ntwo")
    var covered = region(300, 22)
    covered.exclusions = [CGRect(x: 0, y: 0, width: 300, height: 22)]
    let stopped = flow.fill(covered, following: covered)
    guard case .oversized(let item) = stopped.endReason else {
      Issue.record("\(stopped.endReason)")
      return
    }
    var enough = covered
    enough.height = item.neededSize.height + 0.01
    #expect(!flow.fill(enough).isEmpty)
    let forced = Pages(flow, atMost: 10) { _ in covered }
    #expect(forced.isOver && forced.fragments.flatMap(\.shownText).joined() == "onetwo")
    let open = region(300, 22)
    let left = flow.fill(covered, following: open)
    #expect(left.isEmpty && left.endReason == .regionFull && !flow.fill(open, from: left.end).isEmpty)
  }

  @Test(arguments: [Placement.top(maximumLead: 2), .bottom(maximumLead: 2), .wrap(side: .left, width: 60, spacing: 5)])
  func aForcedFigureIsPlacedEvenWhereNothingIsFree(_ placement: Placement) {
    let flow = FlowTests.flow("one\n\n![](small.png)", rule: image(placement))
    var covered = region(300, 60)
    covered.exclusions = [CGRect(x: 0, y: 25, width: 300, height: 35)]
    let pages = Pages(flow, atMost: 10) { _ in covered }
    #expect(pages.isOver && pages.fragments.flatMap(\.images).count == 1)
    #expect(pages.fragments.flatMap(\.forced).count == 1)
  }

  @Test(arguments: [Placement.inline, .top(maximumLead: 2), .bottom(maximumLead: 2)], [OversizedPolicy.stop, .force])
  func aFigureDoesNotWaitForALargerRegionThatIsCovered(_ placement: Placement, _ oversized: OversizedPolicy) {
    let flow = FlowTests.flow("one\n\n![](small.png)", rule: image(placement))
    let small = region(40, 60)
    var covered = region(600, 700)
    covered.exclusions = [CGRect(x: 0, y: 0, width: 600, height: 700)]
    let pages = Pages(flow, atMost: 10, oversized: oversized) { $0 % 2 == 0 ? small : covered }
    #expect(pages.fragments.allSatisfy { $0.usedHeight.isFinite })
    #expect(pages.isOver && pages.fragments.flatMap(\.images).count == 1)
  }

  @Test(arguments: 1...16) func smallRegionsMostlyCoveredStillEnd(_ seed: Int) {
    var random = SeededNumbers(seed)
    let regions = (0..<7).map { _ in
      var region = FlowTests.randomRegion(&random)
      region.height = .random(in: 15...140, using: &random)
      let width = region.fullWidthColumn.width
      region.exclusions = (0..<Int.random(in: 0...3, using: &random)).map { _ in
        CGRect(
          x: .random(in: -20...width / 2, using: &random), y: .random(in: -10...region.height, using: &random),
          width: .random(in: 20...width * 1.2, using: &random), height: .random(in: 10...140, using: &random))
      }
      return region
    }
    let flow = FlowTests.flow(FlowFigureTests.source) { FlowFigureTests.rule($0, seed) }
    let whole = Pages(flow) { _ in region(400, .infinity) }.fragments
    let forced = Pages(flow, atMost: 3_000) { regions[$0 % 7] }
    #expect(forced.isOver)
    #expect(forced.fragments.flatMap(\.shownFigures).sorted() == whole.flatMap(\.shownFigures).sorted())
    #expect(
      FlowTests.words(forced.fragments.flatMap(\.shownText)).joined()
        == FlowTests.words(whole.flatMap(\.shownText)).joined())
    #expect(forced.fragments.allSatisfy { $0.usedHeight.isFinite && $0.images.allSatisfy { $0.frame.minY >= -0.01 } })
    var at = MarkdownPosition.start
    for i in 0..<3_000 {
      var page = flow.fill(regions[i % 7], from: at, following: regions[(i + 1) % 7])
      if case .oversized = page.endReason {
        #expect(page.isEmpty && page.end == at)
        page = flow.fill(regions[i % 7], from: at, following: regions[(i + 1) % 7], oversized: .force)
      }
      at = page.end
      if page.isFinished { return }
    }
    Issue.record("the loop did not end")
  }

  @Test func aTableTooWideStopsAnEndlessRegionToo() {
    let cells = (0..<9).map { "unbreakable\($0)" }.joined(separator: " | ")
    let flow = FlowTests.flow("one\n\n| \(cells) |\n|" + String(repeating: "---|", count: 9) + "\n| \(cells) |")
    let endless = region(200, .infinity)
    let first = flow.fill(endless)
    #expect(first.usedHeight.isFinite && first.lines.count == 1)
    guard case .oversized = flow.fill(endless, from: first.end).endReason else {
      Issue.record("not oversized")
      return
    }
    let forced = flow.fill(endless, oversized: .force)
    #expect(forced.isFinished && forced.usedHeight.isFinite && forced.forced.count == 1)
  }

  @Test func aSideFigureAvoidsExclusionsInAnyOrder() throws {
    let flow = FlowTests.flow(
      "![](small.png)\n\n" + FlowTests.prose, rule: image(.wrap(side: .left, width: 60, spacing: 5)))
    let height = try #require(flow.fill(region(400, 600)).images.first).frame.height
    let holes = [
      CGRect(x: 0, y: 1.2 * height, width: 60, height: 0.8 * height),
      CGRect(x: 0, y: 0, width: 60, height: 0.5 * height),
    ]
    for exclusions in [holes, holes.reversed()] {
      var region = region(400, 600)
      region.exclusions = exclusions
      let figure = try #require(flow.fill(region).images.first).frame
      #expect(exclusions.allSatisfy { !$0.insetBy(dx: 0.01, dy: 0.01).intersects(figure) })
    }
  }

  @Test(arguments: [24, 40, 90] as [CGFloat]) func veryNarrowColumnsStillEnd(_ width: CGFloat) {
    let flow = FlowTests.flow(Self.mixed)
    let pages = Pages(flow, atMost: 4_000) { _ in region(width, 260, columns: 2) }.fragments
    complete(pages, flow)
  }

  @Test(arguments: [5, 30, 77, 140] as [CGFloat]) func aLoopThatStopsAtWhatIsTooLargeAlwaysEnds(_ height: CGFloat) {
    let flow = FlowTests.flow(Self.mixed)
    var at = MarkdownPosition.start
    var stops = 0
    var calls = 0
    while calls < 4_000 {
      calls += 1
      let region = region(200, height, columns: 2)
      var page = flow.fill(region, from: at)
      if case .oversized = page.endReason, page.isEmpty {
        stops += 1
        page = flow.fill(region, from: at, oversized: .force)
      }
      #expect(page.isFinished || page.end != at)
      guard !page.isFinished, page.end != at else { break }
      at = page.end
    }
    #expect(calls < 4_000 && stops > 0)
  }
}
