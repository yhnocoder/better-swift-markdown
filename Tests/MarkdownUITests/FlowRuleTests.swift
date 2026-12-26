import CoreGraphics
import Foundation
import MarkdownCore
import Testing

@testable import MarkdownUI

@Suite(.timeLimit(.minutes(1)))
struct FlowRuleTests {
  private let line: CGFloat = 21.6
  private func flow(
    _ source: String, _ options: FlowOptions = FlowOptions(),
    rule: @Sendable (MDBlock) -> BlockRule = { _ in BlockRule() }
  ) -> MarkdownFlow { FlowTests.flow(source, options, rule: rule) }

  private func text(_ i: Int, lines: Int = 3) -> String {
    (0..<lines).map { "p\(i)l\($0)" }.joined(separator: "<br>")
  }

  private func shown(_ fragment: MarkdownFragment) -> [String] { FlowTests.words(fragment.shownText) }

  private func region(_ width: CGFloat = 300, _ height: CGFloat, columns: Int = 1) -> MarkdownRegion {
    MarkdownRegion(width: width, height: height, columns: columns, gap: 20)
  }

  @Test func paragraphsKeepTwoLinesOnBothSides() {
    let flow = flow([text(0), text(1, lines: 5)].joined(separator: "\n\n"))
    let whole = flow.fill(region(300, .infinity))
    let bottoms = whole.lines.map(\.frame.maxY)
    #expect(flow.fill(region(300, bottoms[3] + 1)).lines.count == 3)
    #expect(flow.fill(region(300, bottoms[4] + 1)).lines.count == 5)
    #expect(flow.fill(region(300, bottoms[6] + 1)).lines.count == 6)
    #expect(flow.fill(region(300, bottoms[7] + 1)).isFinished)
  }

  @Test func aHeadingMovesWithItsText() {
    let flow = flow([text(0), "## head", text(1, lines: 6)].joined(separator: "\n\n"))
    let bottoms = flow.fill(region(300, .infinity)).lines.map(\.frame.maxY)
    #expect(shown(flow.fill(region(300, bottoms[4] + 1))) == ["p0l0", "p0l1", "p0l2"])
    #expect(shown(flow.fill(region(300, bottoms[5] + 1))).count == 6)
  }

  @Test func rulesThatCannotBeKeptAreReported() {
    let source = "## head\n\n" + text(1, lines: 6)
    let flow = flow(source) { block in
      var rule = BlockRule()
      if case .paragraph = block.kind { rule.keepTogether = true }
      return rule
    }
    let first = flow.fill(region(300, 90))
    #expect(shown(first) == ["head"] && first.relaxed.map(\.rule) == [.headingWithBody])
    let second = flow.fill(region(300, 90), from: first.end)
    #expect(second.bodyLineCount == 4 && second.relaxed.map(\.rule) == [.keepTogether])
    #expect(first.endReason == .regionFull)
    let roomy = flow.fill(region(300, 90), following: region(300, 600))
    #expect(roomy.isEmpty && roomy.endReason == .regionFull && roomy.end == .start)
  }

  @Test func explicitBreaksHappenOnce() {
    let flow = flow(["a", "b", "c", "d"].joined(separator: "\n\n")) { block in
      var rule = BlockRule()
      if block.range.lowerBound == 3 { rule.breakBefore = .column }
      if block.range.lowerBound == 6 { rule.breakBefore = .region }
      return rule
    }
    let two = region(300, 400, columns: 2)
    let first = flow.fill(two)
    #expect(first.lines.map(\.column) == [0, 1] && first.endReason == .explicitBreak)
    let second = flow.fill(two, from: first.end)
    #expect(second.isFinished && shown(second) == ["c", "d"])
    #expect(flow.fill(region(300, 400)).endReason == .explicitBreak)
  }

  @Test func aStartNeedsEnoughLines() {
    let flow = flow([text(0, lines: 4), text(1, lines: 8)].joined(separator: "\n\n"))
    let short = flow.fill(region(300, 100), minimumStartLines: 5)
    #expect(short.isEmpty && short.endReason == .tooFewStartLines && short.end == .start)
    #expect(flow.fill(region(300, 140), minimumStartLines: 5).bodyLineCount >= 5)
    #expect(self.flow(text(0)).fill(region(300, 100), minimumStartLines: 5).isFinished)
    let later = flow.fill(region(300, 100))
    #expect(!flow.fill(region(300, 60), from: later.end, minimumStartLines: 5).isEmpty)
  }

  @Test func anImageMovesOnBeforeItShrinks() {
    let flow = flow(text(0) + "\n\n![](tall.png)\n\n" + text(1))
    let page = region(300, 640)
    let first = flow.fill(page)
    #expect(first.images.isEmpty && first.endReason == .regionFull)
    let second = flow.fill(page, from: first.end)
    #expect(second.images.first?.frame.height == 600)
    let short = region(300, 300)
    let shrunk = flow.fill(short, from: flow.fill(short).end)
    #expect(shrunk.images.count == 1 && (shrunk.images.first?.frame.height ?? 0) < 300 && shrunk.usedHeight <= 300)
    let left = flow.fill(short, from: flow.fill(short).end, following: page)
    #expect(left.isEmpty && left.endReason == .regionFull)
  }

  @Test func whatCannotFitStopsOrIsForced() {
    let flow = flow(text(0) + "\n\n![](tall.png)")
    let tiny = region(300, 100)
    let first = flow.fill(tiny)
    let stopped = flow.fill(tiny, from: first.end)
    guard case .oversized(let item) = stopped.endReason else {
      Issue.record("\(stopped.endReason)")
      return
    }
    #expect(stopped.isEmpty && item.neededSize.height > 100 && stopped.end == first.end)
    var enough = tiny
    enough.height = item.neededSize.height + 0.01
    #expect(flow.fill(enough, from: first.end).images.count == 1)
    let forced = flow.fill(tiny, from: first.end, oversized: .force)
    #expect(forced.isFinished && forced.forced.count == 1 && forced.usedHeight <= 100)
    let sliver = flow.fill(region(300, 10), oversized: .force)
    #expect(sliver.lines.count == 1 && sliver.forced.count == 1)
    #expect(flow.fill(region(300, 10)).isEmpty)
    #expect(self.flow("one").fill(region(300, 10), oversized: .force).isFinished)
  }

  @Test func aCutTableRepeatsItsHeaderAndMarksIt() {
    let rows = (0..<12).map { "| r\($0) | x |" }.joined(separator: "\n")
    let flow = flow("| h1 | h2 |\n|---|---|\n" + rows)
    let pages = Pages(flow) { _ in region(300, 160) }.fragments
    #expect(pages.count > 2)
    for page in pages.dropFirst() {
      #expect(page.lines.first?.isRepeated == true && page.lines.dropFirst().allSatisfy { !$0.isRepeated })
    }
    #expect(pages.reduce(0) { $0 + $1.bodyLineCount } == 13)
    let tight = Pages(flow) { _ in region(300, 50) }.fragments
    #expect(tight.allSatisfy { page in page.lines.allSatisfy { !$0.isRepeated } })
    #expect(tight.reduce(0) { $0 + $1.bodyLineCount } == 13)
  }

  @Test func aRowTallerThanTheColumnIsCutBetweenItsLines() {
    let long = (0..<20).map { "x\($0)" }.joined(separator: "<br>")
    let flow = flow("| h | k |\n|---|---|\n| \(long) | one |")
    let pages = Pages(flow) { _ in region(300, 150) }
    #expect(pages.isOver && pages.fragments.count > 3)
    #expect(pages.fragments.allSatisfy { $0.forced.isEmpty && $0.usedHeight <= 150 })
    #expect(shown(flow.fill(region(300, .infinity))).sorted() == pages.fragments.flatMap(shown).sorted())
  }

  @Test func aWideTableIsScaledAndStillAnswersPoints() {
    let cells = (0..<8).map { "longword\($0)" }
    let row = "| " + cells.joined(separator: " | ") + " |"
    let source = row + "\n" + "|" + String(repeating: "---|", count: 8) + "\n" + row
    var options = FlowOptions()
    options.minimumScales.table = 0.3
    let flow = flow(source, options)
    let fragment = flow.fill(region(400, 600))
    #expect(fragment.isFinished && fragment.forced.isEmpty)
    let boxes = FlowFigureTests.boxes(fragment).text
    #expect(boxes.count == 16 && boxes.allSatisfy { $0.maxX <= 400 && $0.height < line })
    for box in boxes {
      guard case .text(let offset) = fragment.hit(CGPoint(x: box.minX + 1, y: box.midY)) else {
        Issue.record("no text")
        continue
      }
      #expect(fragment.selectionRects(offset..<offset + 1).contains { $0.rect.intersects(box) })
    }
    guard case .oversized(let item) = self.flow(source).fill(region(400, 600)).endReason else {
      Issue.record("not oversized")
      return
    }
    #expect(item.neededSize.width > 400)
  }

  @Test func aTableTooWideIsReportedOnceWithASizeThatHoldsIt() {
    let cells = (0..<9).map { "unbreakable\($0)" }.joined(separator: " | ")
    let source =
      "| \(cells) |\n|" + String(repeating: "---|", count: 9) + "\n" + (0..<3).map { _ in "| \(cells) |\n" }.joined()
    let flow = flow(source)
    guard case .oversized(let item) = flow.fill(region(200, 400)).endReason else {
      Issue.record("not oversized")
      return
    }
    #expect(item.neededSize.width > 200 && item.neededSize.height > 0)
    let enough = flow.fill(region(item.neededSize.width + 0.01, item.neededSize.height + 0.01))
    #expect(!enough.isEmpty && enough.forced.isEmpty)
    let forced = flow.fill(region(200, 400), oversized: .force)
    #expect(forced.isFinished && forced.forced.map(\.source) == [item.source])
  }

  @Test(arguments: 1...12) func rulesNotReportedAsGivenUpAreKept(_ seed: Int) {
    var random = SeededNumbers(seed)
    let source = (0..<14).map { i in
      i % 4 == 0 ? "## h\(i)" : text(i, lines: Int.random(in: 1...9, using: &random))
    }.joined(separator: "\n\n")
    let flow = flow(source)
    let regions = (0..<200).map { _ in FlowTests.randomRegion(&random) }
    let pages = Pages(flow) { regions[$0] }
    #expect(pages.isOver)
    var columns: [(lines: [MarkdownFragment.Line], isExempt: Bool)] = []
    for page in pages.fragments {
      for column in page.columnFrames.indices {
        let lines = page.lines.filter { $0.column == column }
        if !lines.isEmpty { columns.append((lines, !page.relaxed.isEmpty || !page.forced.isEmpty)) }
      }
    }
    for (this, next) in zip(columns, columns.dropFirst()) where !this.isExempt {
      let last = this.lines.last!
      if case .heading = flow.document.blocks[last.block].kind { Issue.record("a heading ends a column") }
      if next.lines[0].block == last.block {
        #expect(this.lines.filter { $0.block == last.block }.count >= 2)
        #expect(next.lines.filter { $0.block == last.block }.count >= 2)
      } else if this.lines.count > 1, case .heading = flow.document.blocks[this.lines[this.lines.count - 2].block].kind
      {
        #expect(flow.fill(region(300, .infinity)).lines.filter { $0.block == last.block }.count == 1)
      }
    }
  }

  @Test func floatsAreTakenAheadAndNotRepeated() {
    let source = (0..<4).map { text($0) }.joined(separator: "\n\n") + "\n\n![](small.png)\n\n" + text(9)
    for (lead, page) in [(4, 0), (3, 1)] {
      let flow = flow(source) { block in
        var rule = BlockRule()
        rule.placement = .top(maximumLead: lead)
        return rule
      }
      let pages = Pages(flow) { _ in region(300, 160) }.fragments
      #expect(pages.map(\.images.count).firstIndex(of: 1) == page)
      #expect(pages.reduce(0) { $0 + $1.images.count } == 1)
      #expect(pages[page].images[0].frame.minY < 30)
    }
  }

  @Test(arguments: [2, 3]) func otherFloatsAreNotCountedInALead(_ lead: Int) {
    let source = "\(text(0))\n\n![](small.png)\n\n\(text(1))\n\n![](small.png)\n\n![](small.png)\n\n\(text(2))"
    let flow = flow("\(source)\n\n![](small.png)\n\n\(text(3))") { _ in
      var rule = BlockRule()
      rule.placement = .top(maximumLead: lead)
      return rule
    }
    #expect(flow.fill(region(300, 400)).images.count == lead + 1)
  }

  @Test func deferredFloatsWaitAndThenArePlaced() {
    let flow = flow("![](small.png)\n\n" + text(0)) { _ in
      var rule = BlockRule()
      rule.placement = .top(maximumLead: 2)
      return rule
    }
    let first = flow.fill(region(300, 300), floats: .deferred)
    #expect(first.images.isEmpty && !first.isFinished && first.end.pending == [0])
    let second = flow.fill(region(300, 300), from: first.end, floats: .deferred)
    #expect(second.images.count == 1 && second.isFinished)
    #expect(flow.fill(region(300, 300)).images.count == 1)
  }

  @Test func aFloatThatNeverFitsWaitsUntilTheTextIsOver() {
    let flow = flow("![](tall.png)\n\n" + text(0, lines: 6)) { _ in
      var rule = BlockRule()
      rule.placement = .top(maximumLead: 0)
      return rule
    }
    let first = flow.fill(region(300, 90))
    #expect(first.waitingFloats.count == 1 && first.bodyLineCount > 0)
    let pages = Pages(flow, oversized: .stop) { _ in region(300, 90) }
    guard case .oversized = pages.fragments.last?.endReason else {
      Issue.record("not oversized")
      return
    }
    #expect(pages.fragments.reduce(0) { $0 + $1.bodyLineCount } == 6)
  }

  @Test func aSpanSplitsTheRegionAndTheColumnsAboveAreBalanced() {
    let source = (0..<4).map { text($0) }.joined(separator: "\n\n") + "\n\n# wide\n\n" + text(5) + "\n\n" + text(6)
    let flow = flow(source) { block in
      var rule = BlockRule()
      if case .heading = block.kind { rule.span = .all }
      return rule
    }
    let fragment = flow.fill(region(620, 800, columns: 2))
    let heading = fragment.lines.first { $0.column == nil }!
    #expect(fragment.isFinished && fragment.blockFrames.first { $0.column == nil }?.frame.width == 620)
    let above = fragment.lines.filter { $0.frame.maxY <= heading.frame.minY }
    #expect(above.filter { $0.column == 0 }.count == 6 && above.filter { $0.column == 1 }.count == 6)
    #expect(fragment.lines.filter { $0.frame.minY >= heading.frame.maxY }.count == 6)
    let cut = flow.fill(region(620, heading.frame.maxY + 25, columns: 2))
    #expect(cut.endReason == .regionFull && cut.lines.count == 12)
  }

  @Test func coloursDoNotMoveAnything() {
    let flow = flow(FlowTests.prose)
    let fragment = flow.fill(region(300, 400))
    let ctx = CGContext(
      data: nil, width: 300, height: 400, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    fragment.draw(
      in: ctx, clip: CGRect(x: 0, y: 0, width: 300, height: 400), palette: BaselineLook.full.theme.palette
    ) { _ in nil }
    #expect(flow.fill(region(300, 400)).lines == fragment.lines)
  }

  @Test func aPositionSurvivesBeingSaved() throws {
    let flow = flow(FlowTests.prose)
    let fragment = flow.fill(region(300, 130))
    let saved = try JSONEncoder().encode(fragment.end)
    let read = try JSONDecoder().decode(MarkdownPosition.self, from: saved)
    #expect(read == fragment.end)
    #expect(flow.fill(region(300, 130), from: read).lines == flow.fill(region(300, 130), from: fragment.end).lines)
  }
}
