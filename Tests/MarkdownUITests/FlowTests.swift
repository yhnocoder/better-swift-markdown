import CoreGraphics
import Foundation
import MarkdownCore
import Testing

@testable import MarkdownUI

struct SeededNumbers: RandomNumberGenerator {
  var state: UInt64
  init(_ seed: Int) { state = UInt64(seed) &* 0x9E37_79B9_7F4A_7C15 | 1 }

  mutating func next() -> UInt64 {
    state ^= state << 13
    state ^= state >> 7
    state ^= state << 17
    return state
  }
}

struct Pages {
  var fragments: [MarkdownFragment] = []
  var isOver = false

  init(
    _ flow: MarkdownFlow, atMost most: Int = 400, oversized: OversizedPolicy = .force,
    region: (Int) -> MarkdownRegion
  ) {
    var at = MarkdownPosition.start
    while fragments.count < most {
      let i = fragments.count
      let fragment = flow.fill(region(i), from: at, following: region(i + 1), oversized: oversized)
      fragments.append(fragment)
      at = fragment.end
      if fragment.isFinished {
        isOver = true
        return
      }
      if case .oversized = fragment.endReason { return }
    }
  }
}

extension MarkdownFragment {
  var shownFigures: [String] {
    var out: [String] = []
    items.forEach(in: LocalSpace()) { item, space in
      guard !space.isRepeated else { return }
      switch item {
      case .image(let slot): out.append("image \(slot.src) \(slot.nth)")
      case .diagram(_, let texts, _): out.append("diagram " + texts.map(\.text).joined())
      default: break
      }
    }
    return out
  }

  var shownText: [String] {
    var out: [String] = []
    items.forEach(in: LocalSpace()) { item, space in
      guard case .text(let t) = item, !space.isRepeated else { return }
      out += t.lines.map { (t.display.string.string as NSString).substring(with: $0.range) }
    }
    return out
  }

  var textBySource: [(source: Int, text: String)] {
    var out: [(source: Int, text: String)] = []
    items.forEach(in: LocalSpace()) { item, space in
      guard case .text(let t) = item, !space.isRepeated else { return }
      for line in t.lines {
        let text = (t.display.string.string as NSString).substring(with: line.range)
        out.append((t.display.toSource[safe: line.range.location] ?? t.display.endSource, text))
      }
    }
    return out
  }
}

extension [MarkdownFragment] {
  var textInSourceOrder: String {
    let lines = flatMap(\.textBySource).enumerated()
      .sorted { ($0.element.source, $0.offset) < ($1.element.source, $1.offset) }
    return FlowTests.words(lines.map(\.element.text)).joined()
  }
}

@Suite(.timeLimit(.minutes(1)))
struct FlowTests {
  static func flow(
    _ source: String, _ options: FlowOptions = FlowOptions(), typography: MarkdownTypography = testTheme.typography,
    rule: @Sendable (MDBlock) -> BlockRule = { _ in BlockRule() }
  ) -> MarkdownFlow {
    _ = testFonts
    return MarkdownFlow(
      MarkdownDocument(source), typography: typography, resources: BaselineResources(math: engines), options: options,
      rule: rule)
  }

  @Test(arguments: BaselineDocument.all) func oneEndlessColumnIsTheSingleColumnLayout(_ sample: BaselineDocument) {
    for width in [320, 628] as [CGFloat] {
      let flow = Self.flow(sample.source, FlowOptions(overflow: .allow))
      let fragment = flow.fill(MarkdownRegion(width: width, height: .infinity))
      let layout = MarkdownLayout.make(
        flow.document, width: width, theme: testTheme, layout: nil, resources: BaselineResources(math: engines))
      #expect(fragment.isFinished)
      #expect(abs(fragment.usedHeight - layout.size.height) < 0.02)
      var (have, want) = (BaselineDump(theme: testTheme), BaselineDump(theme: testTheme))
      for case .group(_, let inner) in fragment.items { have.items(inner, runs: false, indent: "") }
      want.items(layout.laid.items, runs: false, indent: "")
      #expect(BaselineDump.differences(have.lines, want.lines).prefix(4) == [])
      #expect(fragment.images == layout.images)
      for (frame, block) in zip(layout.blockFrames, fragment.blockFrames) {
        #expect(abs(frame.minY - block.frame.minY) < 0.01 && abs(frame.maxY - block.frame.maxY) < 0.01)
      }
    }
  }

  static func randomRegion(_ random: inout SeededNumbers) -> MarkdownRegion {
    let columns = Int.random(in: 1...3, using: &random)
    var x: CGFloat = 0
    let isEven = Bool.random(using: &random)
    let even = CGFloat.random(in: 120...420, using: &random)
    let all = (0..<columns).map { _ in
      let width = isEven ? even : .random(in: 120...420, using: &random)
      defer { x += width + 20 }
      return MarkdownRegion.Column(x: x, width: width)
    }
    var region = MarkdownRegion(columns: all, height: .random(in: 90...700, using: &random))
    region.balance = [.never, .atEnd, .always].randomElement(using: &random)!
    return region
  }

  static func words(_ text: [String]) -> [String] {
    text.map { String($0.filter { !$0.isWhitespace && $0 != "-" && $0 != "\u{2028}" && $0 != "\u{FFFC}" }) }.filter {
      !$0.isEmpty
    }
  }

  @Test(arguments: BaselineDocument.all) func everyCharacterIsShownOnceInOrderAndInsideTheRegion(
    _ sample: BaselineDocument
  ) {
    let whole = Self.flow(sample.source).fill(MarkdownRegion(width: 400, height: .infinity))
    let text = Self.words(whole.shownText).joined()
    for seed in 1...6 {
      var random = SeededNumbers(seed)
      var typography = testTheme.typography
      if seed % 2 == 0 { typography.paragraphs = .publication }
      let regions = (0..<401).map { _ in Self.randomRegion(&random) }
      let pages = Pages(Self.flow(sample.source, typography: typography)) { regions[$0] }
      #expect(pages.isOver, "seed \(seed)")
      #expect(Self.words(pages.fragments.flatMap(\.shownText)).joined() == text, "seed \(seed)")
      #expect(pages.fragments.flatMap(\.shownFigures).sorted() == whole.shownFigures.sorted(), "seed \(seed)")
      for (before, after) in zip(pages.fragments, pages.fragments.dropFirst()) { #expect(before.end == after.start) }
      for (i, page) in pages.fragments.enumerated() {
        for (column, frame) in page.columnFrames.enumerated() where frame.height > 0 {
          let bottom = page.blockFrames.filter { $0.column == column }.map(\.frame.maxY).max() ?? 0
          #expect(abs(bottom - frame.maxY) < 0.01, "seed \(seed) page \(i) column \(column)")
        }
      }
      for (i, page) in pages.fragments.enumerated() where page.forced.isEmpty {
        let region = regions[i]
        #expect(page.usedHeight <= region.height + 0.01, "seed \(seed) page \(i)")
        for line in page.lines {
          #expect(line.frame.maxY <= page.usedHeight + 0.01, "seed \(seed) page \(i) \(line)")
        }
      }
    }
  }

  @Test(arguments: [100, 170, 260, 700] as [CGFloat]) func columnsAreFilledLikeRegionsOneAfterAnother(
    _ height: CGFloat
  ) {
    let source = BaselineDocument.all.map(\.source).joined(separator: "\n\n")
    var options = FlowOptions()
    options.keep.linesAtColumnTop = options.keep.linesAtRegionTop
    let flow = Self.flow(source, options)
    var together = MarkdownRegion(width: 640, height: height, columns: 3, gap: 20)
    together.balance = .never
    let one = MarkdownRegion(width: together.columns[0].width, height: height)
    let wide = Pages(flow) { _ in together }
    let narrow = Pages(flow) { _ in one }
    #expect(wide.isOver && narrow.isOver)
    let rows = { (pages: Pages) in
      pages.fragments.flatMap(\.lines).map { "\($0.source) \($0.isRepeated) \($0.frame.minY) \($0.frame.height)" }
    }
    #expect(rows(wide) == rows(narrow))
    #expect(wide.fragments.flatMap(\.relaxed) == narrow.fragments.flatMap(\.relaxed))
  }

  @Test func preparingBlocksInAnyOrderGivesTheSame() {
    let source = BaselineDocument.all.map(\.source).joined(separator: "\n\n")
    let (forwards, backwards) = (Self.flow(source), Self.flow(source))
    for i in (0..<backwards.count).reversed() { _ = backwards.block(i) }
    let region = MarkdownRegion(width: 640, height: 500, columns: 2, gap: 20)
    let pages = [forwards, backwards].map { flow in Pages(flow) { _ in region }.fragments }
    #expect(pages[0].map(\.lines) == pages[1].map(\.lines))
    #expect(pages[0].map(\.images) == pages[1].map(\.images))
    #expect(pages[0].map(\.end) == pages[1].map(\.end))
  }

  static let prose = (0..<12).map { i in
    "第\(i)段：排版的单位是行，一段文字可以从任意一行之后断开，part \(i) goes on in English for a while，再回到中文结束。"
  }.joined(separator: "\n\n")

  @Test func aRegionEndsWithBalancedColumnsAndTrialFillsChangeNothing() {
    for source in [Self.prose, "# 标题\n\n" + Self.prose + "\n\n## 小节\n\n- 一\n- 二\n\n" + Self.prose] {
      for columns in 2...4 {
        let flow = Self.flow(source)
        var region = MarkdownRegion(width: 200 * CGFloat(columns), height: 4_000, columns: columns, gap: 16)
        region.balance = .never
        let plain = flow.fill(region)
        region.balance = .atEnd
        let even = flow.fill(region)
        #expect(plain.isFinished && even.isFinished)
        #expect(plain.columnFrames.filter { $0.height > 0 }.count == 1)
        #expect(even.columnFrames.allSatisfy { $0.height > 0 })
        #expect(even.relaxed == plain.relaxed && even.shownText.joined() == plain.shownText.joined())
        region.height = even.usedHeight
        #expect(flow.fill(region).isFinished)
        region.height = even.usedHeight - 1
        region.balance = .never
        #expect(!flow.fill(region).isFinished)
        region.height = 4_000
        #expect(flow.fill(region).lines == plain.lines)
      }
    }
  }
}
