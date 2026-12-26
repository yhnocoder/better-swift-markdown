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
