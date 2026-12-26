import CoreGraphics
import CoreText
import Foundation
import MarkdownCore
import Testing

@testable import MarkdownUI

@Suite(.timeLimit(.minutes(1)))
struct FlowFigureTests {
  static let source: String = {
    var parts: [String] = []
    let figures = [
      "![](wide.png \"宽图\")", "![](tall.png \"高图\")", "![](small.png)", "```mermaid\ngraph TD; A-->B\n```",
    ]
    for i in 0..<24 {
      if i % 7 == 0 { parts.append("# 标题\(i)") }
      if i % 5 == 1 { parts.append("## 小节\(i)") }
      parts.append("第\(i)段，" + String(repeating: "一段文字可以从任意一行之后断开 and go on，", count: 1 + i * 7 % 5) + "完。")
      if i % 3 == 2 { parts.append(figures[i / 3 % 4]) }
      if i % 8 == 3 { parts.append("- 列表\(i)甲\n- 列表\(i)乙\n  1. 内\(i)") }
      if i % 9 == 4 { parts.append("```\ncode \(i)\nmore \(i)\n```") }
      if i % 11 == 6 { parts.append("| a\(i) | b |\n|---|---|\n| 1 | 2 |\n| 3 | 4 |") }
      if i % 10 == 7 { parts.append("> 引用\(i)的文字，也要避开图") }
    }
    return parts.joined(separator: "\n\n")
  }()

  static func rule(_ block: MDBlock, _ seed: Int) -> BlockRule {
    var random = SeededNumbers(seed &* 7919 &+ block.range.lowerBound)
    var rule = BlockRule()
    let roll = Int.random(in: 0..<20, using: &random)
    if roll == 0 { rule.breakBefore = .column }
    if roll == 1 { rule.breakBefore = .region }
    if roll == 2 { rule.keepTogether = true }
    if roll == 3 { rule.keepWithNext = true }
    if case .heading(1) = block.kind, Bool.random(using: &random) { rule.span = .all }
    if Bool.random(using: &random) { rule.captionPrefix = CaptionPrefix("图") }
    let lead = Int.random(in: 0...6, using: &random)
    rule.placement =
      switch Int.random(in: 0..<5, using: &random) {
      case 0: .inline
      case 1: .top(maximumLead: lead)
      case 2: .bottom(maximumLead: lead)
      case 3: .wrap(side: .left, width: 90, spacing: 10)
      default: .wrap(side: .right, width: 110, spacing: 10)
      }
    if block.onlyImage != nil, Int.random(in: 0..<3, using: &random) == 0 { rule.span = .all }
    return rule
  }

  static func region(_ random: inout SeededNumbers, excluding: Bool) -> MarkdownRegion {
    var region = FlowTests.randomRegion(&random)
    region.height = .random(in: 300...800, using: &random)
    if excluding, Bool.random(using: &random) {
      let wide = region.fullWidthColumn
      region.exclusions = [
        CGRect(
          x: .random(in: 0...wide.width, using: &random), y: .random(in: 0...200, using: &random),
          width: .random(in: 20...200, using: &random), height: .random(in: 20...150, using: &random))
      ]
    }
    return region
  }

  static func boxes(_ fragment: MarkdownFragment) -> (text: [CGRect], figures: [CGRect]) {
    var out: (text: [CGRect], figures: [CGRect]) = ([], [])
    fragment.items.forEach(in: LocalSpace()) { item, space in
      switch item {
      case .text(let t):
        for l in t.lines where l.range.length > 0 {
          let blank = CTLineGetTrailingWhitespaceWidth(l.painted.line)
          let line = CGRect(x: l.origin.x, y: l.top, width: l.painted.width - blank - t.hang, height: l.height)
          let shown = t.display.string.attributedSubstring(from: l.range).string.trimmingCharacters(
            in: .whitespacesAndNewlines)
          if !shown.isEmpty, shown != "\u{FFFC}" { out.text.append(space.toOuter(line).insetBy(dx: 1, dy: 1)) }
        }
      case .image(let slot): out.figures.append(space.toOuter(slot.frame))
      case .diagram(_, _, let r): out.figures.append(space.toOuter(r))
      default: break
      }
    }
    return out
  }

  @Test(arguments: 1...24) func everythingIsPlacedOnceAndNothingOverlaps(_ seed: Int) {
    let whole = FlowTests.flow(Self.source).fill(MarkdownRegion(width: 400, height: .infinity))
    var random = SeededNumbers(seed)
    let regions = (0..<401).map { _ in Self.region(&random, excluding: seed % 3 == 0) }
    var options = FlowOptions()
    if seed % 5 == 0 { options.floatsPerRegion = 1 }
    var typography = testTheme.typography
    if seed % 2 == 0 { typography.paragraphs = .publication }
    let flow = FlowTests.flow(Self.source, options, typography: typography) { Self.rule($0, seed) }
    let pages = Pages(flow) { regions[$0] }
    #expect(pages.isOver)
    #expect(
      FlowTests.words(pages.fragments.flatMap(\.shownText)).joined() == FlowTests.words(whole.shownText).joined())
    #expect(pages.fragments.flatMap(\.shownFigures).sorted() == whole.shownFigures.sorted())
    for (i, page) in pages.fragments.enumerated() where page.forced.isEmpty {
      let (text, figures) = Self.boxes(page)
      for box in text + figures {
        #expect(box.maxY <= regions[i].height + 1, "page \(i) \(box)")
      }
      for (k, figure) in figures.enumerated() {
        for other in figures[(k + 1)...] + text[...] {
          #expect(!figure.insetBy(dx: 0.5, dy: 0.5).intersects(other), "page \(i) \(figure) \(other)")
        }
        for hole in regions[i].exclusions {
          #expect(!figure.insetBy(dx: 0.5, dy: 0.5).intersects(hole), "page \(i) \(figure) in \(hole)")
        }
      }
      for hole in regions[i].exclusions {
        for box in text { #expect(!box.intersects(hole), "page \(i) \(box) in \(hole)") }
      }
    }
  }
}
