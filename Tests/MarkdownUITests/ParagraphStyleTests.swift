import CodeUI
import CoreGraphics
import CoreText
import Foundation
import MarkdownCore
import Testing

@testable import MarkdownUI

struct ParagraphStyleTests {
  private static let mixed = """
    他说：“排版（typesetting）的目标，是让读者忘记它的存在。”这句话出自《书籍设计》（第二版），「引文」。段落里有公式 $x^2+y^2$，也有`inline code`和**强调**，还有[链接](https://example.com)。窄栏两端对齐时，前一行放得太满会让后一行太松……因此需要按整段优化——先列出所有位置，再找出最均匀的断法。The quick brown fox jumps over the lazy dog, while typographers consider justification.
    """

  private struct Resources: MarkdownResources {
    var math: MathTypesetter? { engines }
    func imageSize(_ src: String) -> CGSize? { CGSize(width: 100, height: 50) }
    func ref(label: String, target: String?) -> MarkdownRefHit? { nil }
    func highlight(lines: [String], language: String) -> [[CodeRun]]? { nil }
    var mathPreamble: String { "" }
  }

  private func theme(_ change: (inout ParagraphStyles) -> Void) -> MarkdownTheme {
    _ = testFonts
    var theme = testTheme
    change(&theme.typography.paragraphs)
    return theme
  }

  private func body(_ change: (inout ParagraphStyle) -> Void) -> MarkdownTheme { theme { change(&$0.body) } }

  private func layout(_ source: String, width: CGFloat?, _ theme: MarkdownTheme) -> MarkdownLayout {
    MarkdownLayout.make(MarkdownDocument(source), width: width, theme: theme, layout: nil, resources: Resources())
  }

  private func texts(_ layout: MarkdownLayout) -> [TextBlock] { layout.laid.caretTexts }

  private func rightEdge(_ line: TextBlock.Line, in text: TextBlock) -> CGFloat {
    let string = text.display.string.string as NSString
    var end = NSMaxRange(line.range)
    while end > line.range.location, [0x09, 0x20, 0x0A, 0x2028].contains(string.character(at: end - 1)) { end -= 1 }
    let appended = line.painted.appended.reduce(0) { $0 + $1.line.width }
    return line.origin.x + line.painted.x(at: end) + appended
  }

  private func string(_ line: TextBlock.Line, in text: TextBlock) -> String {
    (text.display.string.string as NSString).substring(with: line.range)
  }

  @Test(arguments: [180, 240, 300, 420] as [CGFloat])
  func everyLineButTheLastEndsAtTheRightEdgeOrIsTooLoose(_ width: CGFloat) throws {
    let theme = body {
      $0 = .publication
      $0.hangsPunctuation = false
      $0.hyphenates = true
    }
    let text = try #require(texts(layout(Self.mixed, width: width, theme)).first)
    #expect(text.lines.count > 3)
    for line in text.lines.dropLast() {
      let slack = width - rightEdge(line, in: text)
      #expect(abs(slack) < 0.05 || slack > 0.16 * width - 0.05, "\(string(line, in: text)): \(slack)")
    }
    let shown = text.lines.map { string($0, in: text) }.joined()
    #expect(shown == text.display.string.string)
    #expect(text.lines.allSatisfy { $0.origin.x == 0 })
  }

  @Test(arguments: [ParagraphStyle.LineBreaking.lineByLine, .optimal, .balanced], [false, true])
  func onlyWhatCannotBreakIsWiderThanTheColumn(_ breaking: ParagraphStyle.LineBreaking, _ hyphenates: Bool) throws {
    let source = Self.mixed + " https://example.com/averylongaddress/withoutanyplacetobreak/index.html 结束。"
    let theme = body {
      $0 = .publication
      $0.lineBreaking = breaking
      $0.hyphenates = hyphenates
    }
    for width in stride(from: 24 as CGFloat, through: 400, by: 17) {
      let text = try #require(texts(layout(source, width: width, theme)).first)
      #expect(text.lines.map { string($0, in: text) }.joined() == text.display.string.string)
      for line in text.lines where !line.painted.atoms.contains(where: { $0.box.width > 0.5 * width }) {
        let shown = string(line, in: text).trimmingCharacters(in: .whitespaces)
        let end = rightEdge(line, in: text) - (CJKPunctuation.hangs(shown.unicodeScalars.last!) ? 14 : 0)
        #expect(end <= width + 0.05 || shown.count == 1, "\(width): \(shown) \(end)")
      }
    }
  }

  @Test func theLastLineIsAlignedOnItsOwn() throws {
    let source = String(repeating: "窄栏两端对齐时前一行放得太满", count: 3)
    let left = try #require(texts(layout(source, width: 200, body { $0 = .publication })).first)
    #expect(rightEdge(left.lines[left.lines.count - 1], in: left) < 190)
    let centred = try #require(
      texts(
        layout(
          source, width: 200,
          body {
            $0 = .publication
            $0.lastLineAlignment = .center
          })
      ).first)
    let last = centred.lines[centred.lines.count - 1]
    #expect(abs(last.origin.x + rightEdge(last, in: centred) - 200) < 0.05)
  }

  @Test func aParagraphIsIndentedOnItsFirstLineAndHangsOnTheOthers() throws {
    let theme = body {
      $0.firstLineIndentEms = 2
      $0.hangingIndentEms = 1
    }
    let text = try #require(texts(layout(Self.mixed, width: 240, theme)).first)
    let em = CGFloat(theme.metrics.bodySize)
    #expect(text.lines[0].origin.x == 2 * em)
    #expect(text.lines.dropFirst().allSatisfy { $0.origin.x == em })
    #expect(text.lines.allSatisfy { rightEdge($0, in: text) <= 240.5 })
  }

  @Test(arguments: [ParagraphStyle.LineBreaking.lineByLine, .optimal, .balanced])
  func noLineStartsWithClosingPunctuationOrEndsWithOpening(_ breaking: ParagraphStyle.LineBreaking) throws {
    let closing = Array("、。，．：；！？）」』】〕〙》〉〗］｝〞・")
    let opening = Array("（「『【〔〘《〈〖［｛〝")
    let source =
      closing.map { "文字排版\($0)" }.joined() + opening.map { "断行规则\($0)" }.joined()
      + zip(opening, closing.reversed()).map { "\($0)引\($1)，" }.joined()
    let theme = body {
      $0 = .publication
      $0.lineBreaking = breaking
    }
    for width in stride(from: 90 as CGFloat, through: 200, by: 7) {
      let text = try #require(texts(layout(source, width: width, theme)).first)
      let lines = text.lines.map { string($0, in: text) }
      #expect(lines.dropFirst().allSatisfy { !closing.contains($0.first!) }, "\(width): \(lines)")
      #expect(lines.dropLast().allSatisfy { !opening.contains($0.last!) }, "\(width): \(lines)")
    }
  }

  @Test func adjacentPunctuationLosesItsSpareBlank() throws {
    let source = "书（一），「二」。《三》（四）"
    let wide = try #require(texts(layout(source, width: 600, testTheme)).first)
    let tight = try #require(texts(layout(source, width: 600, body { $0.tightensPunctuation = true })).first)
    let em = CGFloat(testTheme.metrics.bodySize)
    let saved = rightEdge(wide.lines[0], in: wide) - rightEdge(tight.lines[0], in: tight)
    #expect(saved > 2 * em && saved <= 2.5 * em + 0.01, "\(saved / em)")
    let edges = (0...(source as NSString).length).map { tight.lines[0].painted.x(at: $0) }
    #expect(zip(edges, edges.dropFirst()).allSatisfy { $1 - $0 > 0.4 * em }, "\(edges)")
  }

  @Test func punctuationAtALinesEndHangsOutsideTheColumn() throws {
    let source = "排版的目标是让读者忘记，它的存在本身就是一种成功"
    let em = CGFloat(testTheme.metrics.bodySize)
    let width = 11 * em + 1
    let within = try #require(texts(layout(source, width: width, testTheme)).first)
    #expect(string(within.lines[0], in: within) == "排版的目标是让读者忘")
    let hanging = layout(source, width: width, body { $0.hangsPunctuation = true })
    let text = try #require(texts(hanging).first)
    #expect(string(text.lines[0], in: text) == "排版的目标是让读者忘记，")
    #expect(text.hang > 0.5 * em)
    #expect(hanging.laid.items[0].bounds.maxX >= rightEdge(text.lines[0], in: text) - 0.01)
    #expect(hanging.size.width == width)
  }

  @Test func spaceIsNeverAddedInsideAWesternWord() throws {
    let source = "I don’t think it’s what they’re after, col·lega, and that isn’t a thing we’d say in ‘print’ today"
    let text = try #require(texts(layout(source, width: 190, body { $0 = .publication })).first)
    let plain = try #require(texts(layout(source, width: nil, testTheme)).first).lines[0].painted
    let letters = Array(source.utf16)
    for line in text.lines {
      for i in line.range.location..<NSMaxRange(line.range) - 1 where letters[i] != 0x20 && letters[i + 1] != 0x20 {
        let width = line.painted.x(at: i + 1) - line.painted.x(at: i)
        #expect(abs(width - (plain.x(at: i + 1) - plain.x(at: i))) < 0.6, "\(i)")
      }
    }
    let spaced = SpacedText(text.display.string, tightensPunctuation: true)
    #expect(spaced.characters.indices.filter { spaced.hasGap(after: $0) && !spaced.characters[$0].isSpace } == [])
  }

  @Test(arguments: ["甲。」乙", "他说「你好。」然后（再见）。结束", "甲：「乙", "甲（「乙」）丙", "书（一），「二」。《三》（四）"])
  func aCaretStandsAtTheEdgeOfTightenedPunctuation(_ source: String) throws {
    let text = try #require(texts(layout(source, width: 600, body { $0.tightensPunctuation = true })).first)
    let spaced = SpacedText(text.display.string, tightensPunctuation: true)
    let painted = text.lines[0].painted
    for run in CTLineGetGlyphRuns(painted.line) as! [CTRun] {
      for i in 0..<CTRunGetGlyphCount(run) {
        var position = CGPoint.zero
        var index: CFIndex = 0
        CTRunGetPositions(run, CFRange(location: i, length: 1), &position)
        CTRunGetStringIndices(run, CFRange(location: i, length: 1), &index)
        #expect(abs(painted.x(at: index) - position.x - (spaced.cutsBefore[index] ?? 0)) < 0.01, "\(index)")
      }
    }
  }

  @Test(arguments: ["你好。", "Hello, world."])
  func withoutAWidthPunctuationDoesNotHang(_ source: String) {
    let hanging = layout(source, width: nil, body { $0.hangsPunctuation = true })
    #expect(hanging.size.width == layout(source, width: nil, testTheme).size.width)
  }

  @Test func aHyphenIsDrawnButIsNotText() throws {
    let source = "extraordinarily complicated international typographers"
    let text = try #require(texts(layout(source, width: 75, body { $0.hyphenates = true })).first)
    let hyphenated = text.lines.filter { !$0.painted.appended.isEmpty }
    #expect(!hyphenated.isEmpty)
    #expect(text.display.string.string == source)
    #expect(text.lines.allSatisfy { rightEdge($0, in: text) <= 75.01 })
  }

  @Test func addressesAndCodeAreNotHyphenated() throws {
    let source = "see example.com/international/typographers and `internationalization`"
    let text = try #require(texts(layout(source, width: 110, body { $0.hyphenates = true })).first)
    #expect(text.lines.allSatisfy { $0.painted.appended.isEmpty })
  }

  @Test(arguments: [false, true])
  func aPointOnACaretFindsItAgain(_ hyphenates: Bool) {
    let theme = body {
      $0 = .publication
      $0.hyphenates = hyphenates
    }
    let layout = BlockLayout(
      MarkdownDocument(Self.mixed), width: 260, theme: theme, layout: nil, resources: Resources())
    var last: CGRect?
    for text in layout.pieces[0].laid.caretTexts {
      for i in 0..<text.display.string.length {
        let offset = text.display.toSource[i]
        guard let rect = layout.caretRect(MDCaret(offset)) else { continue }
        if let last, abs(last.midY - rect.midY) < 1 { #expect(rect.minX >= last.minX - 0.01) }
        last = rect
        let found = layout.caret(at: CGPoint(x: rect.minX + 0.01, y: rect.midY))
        let again = layout.caretRect(found)
        #expect(abs((again?.minX ?? 0) - rect.minX) < 0.02, "\(offset) \(found.offset)")
      }
    }
  }

  @Test func anInlineFormulasPlaceIsWhereItIsDrawn() throws {
    let layout = BlockLayout(
      MarkdownDocument(Self.mixed), width: 260, theme: body { $0 = .publication }, layout: nil, resources: Resources())
    let start = (Self.mixed as NSString).range(of: "$x^2").location
    let place = try #require(layout.rects(forAtom: start..<start + 9))
    let drawn = layout.pieces[0].laid.items.compactMap { item -> CGRect? in
      if case .math = item { item.bounds } else { nil }
    }
    #expect(drawn.count == 1 && abs(drawn[0].minX - place.minX) < 0.01 && abs(drawn[0].width - place.width) < 0.01)
  }

  @Test func aBalancedHeadingHasNoMoreLinesAndMoreEvenOnes() throws {
    let source = "# The quick brown fox jumps over the lazy dog again and again today"
    let widths = { (theme: MarkdownTheme) throws -> [CGFloat] in
      let text = try #require(self.texts(self.layout(source, width: 300, theme)).first)
      return text.lines.map { self.rightEdge($0, in: text) }
    }
    let full = try widths(testTheme)
    let balanced = try widths(theme { $0.headings = [.publicationHeading] })
    #expect(balanced.count == full.count && full.count > 1)
    #expect(balanced.max()! - balanced.min()! < full.max()! - full.min()!)
  }

  @Test func givenSpaceReplacesAParagraphsOwn() {
    let source = "one\n\ntwo\n\n# three\n\nfour\n\n```\ncode\n```"
    let theme = body {
      $0.spaceBeforeEms = 0
      $0.spaceAfterEms = 2
    }
    let em = CGFloat(theme.metrics.bodySize)
    let gaps = { (frames: [CGRect]) in zip(frames, frames.dropFirst()).map { $1.minY - $0.maxY } }
    let found = gaps(layout(source, width: 300, theme).blockFrames)
    let headingBottom = CGFloat(theme.metrics.headingMargins[0][1])
    for (gap, expected) in zip(found, [2 * em, 2 * em, headingBottom, 2 * em]) { #expect(abs(gap - expected) < 0.01) }
    let edited = BlockLayout(MarkdownDocument(source), width: 300, theme: theme, layout: nil, resources: Resources())
    #expect(zip(gaps(edited.blockFrames), found).allSatisfy { abs($0 - $1) < 0.01 })
  }

  @Test func listAndQuoteParagraphsHaveTheirOwnStyle() throws {
    let theme = theme {
      $0.list.alignment = .right
      $0.quote.lineHeight = 3
    }
    let layout = layout("body\n\n- item\n\n> quote", width: 300, theme)
    let found = texts(layout)
    #expect(found[0].lines[0].origin.x == 0)
    #expect(abs(rightEdge(found[1].lines[0], in: found[1]) - 300) < 0.01)
    #expect(abs(found[2].lines[0].height - 3 * CGFloat(theme.metrics.bodySize)) < 0.01)
  }

  @Test func aFigureAndADisplayFormulaStayCentred() throws {
    let theme = body {
      $0 = .publication
      $0.lastLineAlignment = .right
      $0.firstLineIndentEms = 2
      $0.hangingIndentEms = 1
    }
    for source in ["![](a.png)", "![a](small.png)"] {
      let image = try #require(layout(source, width: 240, theme).images.first)
      #expect(abs(image.frame.midX - 120) < 0.01, "\(source)")
    }
    let formula = try #require(
      layout("前文 $$x+y$$ 后文", width: 300, body { $0 = .publication }).laid.items
        .first { if case .math = $0 { true } else { false } })
    #expect(abs(formula.bounds.midX - 150) < 0.01)
  }

  @Test(arguments: ["😀", "👨‍👩‍👧", "e\u{301}", "链"])
  func bothHalvesOfALinkedCharacterAreTheLink(_ character: String) throws {
    let source = "前[\(character)](https://a.com)文中文测试"
    for theme in [testTheme, body { $0 = .publication }] {
      let layout = BlockLayout(
        MarkdownDocument(source), width: 46, theme: theme, layout: nil, resources: Resources())
      let line = try #require(layout.pieces[0].laid.caretTexts.first).lines[0]
      let left = line.origin.x + line.painted.x(at: 1)
      let right = line.origin.x + line.painted.x(at: 1 + character.utf16.count)
      let y = line.top + line.height / 2
      for part in [0.05, 0.25, 0.75, 0.95] {
        let hit = layout.link(at: CGPoint(x: left + (right - left) * part, y: y))
        #expect(hit?.url == "https://a.com" && hit?.offset == 2, "\(part)")
      }
      #expect(layout.link(at: CGPoint(x: left - 2, y: y)) == nil)
      #expect(layout.link(at: CGPoint(x: right + 2, y: y)) == nil)
    }
  }

  @Test(arguments: ["![a](small.png)这是中文。", "![a](small.png){width=50%}这是中文。"])
  func withoutAWidthPunctuationAfterAnImageDoesNotHang(_ source: String) throws {
    let theme = body {
      $0 = .publication
      $0.lastLineAlignment = .right
    }
    let layout = layout(source, width: nil, theme)
    let text = try #require(texts(layout).first)
    #expect(text.lines.allSatisfy { rightEdge($0, in: text) <= layout.size.width + 0.01 })
    #expect(layout.laid.items.allSatisfy { $0.bounds.maxX <= layout.size.width + 0.01 })
  }

  @Test func aLongWordBeforeManySpacesIsBrokenInGoodTime() throws {
    let theme = body { $0 = .publication }
    let shown = { (spaces: Int) throws -> [String] in
      let source = "veryveryveryverylongword" + String(repeating: " ", count: spaces) + "end"
      let text = try #require(self.texts(self.layout(source, width: 60, theme)).first)
      return text.lines.map { self.string($0, in: text).trimmingCharacters(in: .whitespaces) }
    }
    let few = try shown(2)
    var many: [String] = []
    let time = try ContinuousClock().measure { many = try shown(16000) }
    #expect(many == few && many.count > 2)
    #expect(time < .seconds(3), "\(time)")
  }

  @Test(arguments: ["——", "……"])
  func aDoubledStrokeIsNeitherBrokenNorSpread(_ stroke: String) throws {
    let source = String(repeating: "排版的目标\(stroke)是让读者忘记它", count: 5)
    for width in stride(from: 100 as CGFloat, through: 300, by: 9) {
      let text = try #require(texts(layout(source, width: width, body { $0 = .publication })).first)
      let spaced = SpacedText(text.display.string, tightensPunctuation: true)
      for line in text.lines.dropLast() {
        let end = NSMaxRange(line.range)
        let around = (source as NSString).substring(with: NSRange(location: end - 1, length: 2))
        #expect(around != stroke, "\(width)")
      }
      #expect(
        spaced.characters.indices.allSatisfy {
          !spaced.hasGap(after: $0) || $0 + 1 >= source.count
            || (source as NSString).substring(with: NSRange(location: $0, length: 2)) != stroke
        })
    }
  }

  @Test func aLineBeforeAHardBreakIsNotStretched() throws {
    let source = "前一行放得太满会让后一行太松，字距忽大忽小，因此\\\n需要按整段优化，先列出所有位置，再找出最均匀的断法。"
    let text = try #require(texts(layout(source, width: 200, body { $0 = .publication })).first)
    let shown = text.lines.map { string($0, in: text) }
    let last = try #require(shown.firstIndex { $0.contains("\u{2028}") || $0.contains("\n") })
    #expect(rightEdge(text.lines[last], in: text) < 190)
    #expect(last > 0 && abs(rightEdge(text.lines[0], in: text) - 200) < 14.1)
  }

  @Test func aSelectionCoversWhatIsBetweenItsCarets() throws {
    let layout = BlockLayout(
      MarkdownDocument(Self.mixed), width: 260, theme: body { $0 = .publication }, layout: nil, resources: Resources())
    let text = try #require(layout.pieces[0].laid.caretTexts.first)
    let line = text.lines[1].range
    let from = text.display.toSource[line.location + 2]
    let to = text.display.toSource[line.location + 9]
    let rects = layout.selectionRects(from..<to)
    let left = try #require(layout.caretRect(MDCaret(from))).minX
    let right = try #require(layout.caretRect(MDCaret(to))).minX
    #expect(rects.count == 1 && abs(rects[0].minX - left) < 0.01 && abs(rects[0].maxX - right) < 0.01)
  }

  @Test(arguments: [ParagraphStyle.LineBreaking.lineByLine, .optimal, .balanced])
  func aLineWithTabsStaysInTheColumn(_ breaking: ParagraphStyle.LineBreaking) throws {
    let theme = body {
      $0 = .publication
      $0.lineBreaking = breaking
    }
    let sources = [
      "one two three a\tb c d", "a\tb\tc d e f g h i j k l m n o p q r s t",
      "前一行放得太满\t会让后一行太松，字距忽大忽小，因此需要\t按整段优化，先列出所有位置，再\t找出最均匀的断法。",
      String(repeating: "one two\tthree ", count: 12),
    ]
    for source in sources {
      for width in stride(from: 60 as CGFloat, through: 400, by: 4) {
        let text = try #require(texts(layout(source, width: width, theme)).first)
        for line in text.lines {
          let end = rightEdge(line, in: text)
          let shown = string(line, in: text).trimmingCharacters(in: .whitespaces)
          let hang = shown.unicodeScalars.last.map(CJKPunctuation.hangs) == true ? CGFloat(14) : 0
          #expect(end <= width + hang + 0.05, "\(width): \(shown)")
        }
      }
    }
  }

  @Test(arguments: [
    "中文\t文字\t内容", "one two\tthree\tfour", "a\t\tb", "一二三四五六七八九\t十（十一）\t，十二",
    String(repeating: "word ", count: 14) + "\tfar\tright",
  ])
  func aParagraphWithTabsThatFitsIsOneLine(_ source: String) {
    for breaking in [ParagraphStyle.LineBreaking.lineByLine, .optimal, .balanced] {
      let theme = body {
        $0 = .publication
        $0.hangsPunctuation = false
        $0.lineBreaking = breaking
      }
      let natural = texts(layout(source, width: nil, theme))[0]
      let width = rightEdge(natural.lines[0], in: natural)
      #expect(natural.lines.count == 1)
      #expect(texts(layout(source, width: width + 0.01, theme))[0].lines.count == 1)
      #expect(texts(layout(source, width: width - 0.5, theme))[0].lines.count == 2)
    }
  }

  @Test func linesWithTabsAreAsFullAsTheSystemMakesThem() throws {
    let sources = [
      String(repeating: "one\ttwo three\tfour ", count: 8), "a\tb\tc d e f g h i j k l m n o p q r s t",
      "first\t" + String(repeating: "of us all ", count: 9) + "and\tlast",
    ]
    for source in sources {
      for tracking in [nil, 0.1] {
        for width in stride(from: 60 as CGFloat, through: 500, by: 3) {
          let ranges = { (hyphenates: Bool) in
            let theme = self.body {
              $0.hyphenates = hyphenates
              $0.trackingEms = tracking
            }
            return self.texts(self.layout(source, width: width, theme))[0].lines.map(\.range)
          }
          #expect(ranges(true) == ranges(false), "\(width)")
        }
      }
    }
  }

  @Test func textAfterALinesLastTabIsStillJustified() throws {
    let source = "a\t" + String(repeating: "窄栏两端对齐时前一行放得太满", count: 4)
    let text = try #require(texts(layout(source, width: 200, body { $0 = .publication })).first)
    #expect(text.lines.dropLast().allSatisfy { abs(rightEdge($0, in: text) - 200) < 0.05 })
  }

  @Test(arguments: [
    "internationalization123", "123internationalization", "#internationalization", "internationalization_",
    "internationalization/", "x+internationalization", "internationalization１２３", "１２３internationalization",
  ])
  func aWordWithDigitsOrSymbolsIsNotHyphenated(_ source: String) throws {
    let text = try #require(texts(layout("see " + source, width: 75, body { $0.hyphenates = true })).first)
    #expect(text.lines.count > 2 && text.lines.allSatisfy { $0.painted.appended.isEmpty })
  }

  @Test(arguments: [
    "(internationalization),", "“internationalization”。", "\"internationalization\"!", "**internationalization**:",
    "国际化internationalization国际化", "internationalization—",
  ])
  func punctuationAroundAWordDoesNotKeepItWhole(_ source: String) throws {
    let text = try #require(texts(layout(source, width: 75, body { $0.hyphenates = true })).first)
    #expect(text.lines.contains { !$0.painted.appended.isEmpty })
  }

  @Test func spaceIsGivenBetweenPlainAndTaskItemsToo() {
    let em = CGFloat(testTheme.metrics.bodySize)
    let gap = { (source: String, before: Double?, after: Double?) -> CGFloat in
      let theme = self.theme {
        $0.list.spaceBeforeEms = before
        $0.list.spaceAfterEms = after
      }
      let found = self.texts(self.layout(source, width: 300, theme))
      return found[1].frame.minY - found[0].frame.maxY
    }
    for source in ["- a\n- [ ] b", "- [ ] a\n- b", "- a\n- b", "- [ ] a\n- [x] b"] {
      #expect(abs(gap(source, nil, 3) - 3 * em) < 0.01, "\(source)")
      #expect(abs(gap(source, 2, nil) - 2 * em) < 0.01, "\(source)")
      #expect(abs(gap(source, 2, 3) - 3 * em) < 0.01, "\(source)")
      #expect(abs(gap(source, nil, 0)) < 0.01, "\(source)")
    }
    #expect(gap("- a\n- [ ] b", nil, nil) == CGFloat(testTheme.metrics.listMargin))
    #expect(gap("- [ ] a\n- b", nil, nil) == CGFloat(testTheme.metrics.listMargin))
  }

  @Test func anItemsOwnMarginHoldsWhereItsParagraphHasNoSpace() {
    let theme = theme {
      $0.list.spaceBeforeEms = 0
      $0.list.spaceAfterEms = 0
    }
    let gap = { (source: String) -> CGFloat in
      let found = self.texts(self.layout(source, width: 240, theme))
      return found[1].frame.minY - found[0].frame.maxY
    }
    let margin = CGFloat(theme.metrics.headingMargins[0][1])
    #expect(margin > 0)
    for source in ["- # Title\n- b", "- # Title\n- [ ] b", "- # Title\n\n\n* b"] {
      #expect(abs(gap(source) - margin) < 0.01, "\(source)")
    }
  }

  @Test func spaceIsGivenAroundNestedItemsToo() {
    let em = CGFloat(testTheme.metrics.bodySize)
    let gaps = { (source: String, before: Double?, after: Double?) -> [CGFloat] in
      let theme = self.theme {
        $0.list.spaceBeforeEms = before
        $0.list.spaceAfterEms = after
      }
      let frames = self.texts(self.layout(source, width: 300, theme)).map(\.frame)
      return zip(frames, frames.dropFirst()).map { $1.minY - $0.maxY }
    }
    for source in ["- a\n  - b\n- c", "- a\n  - [ ] b\n- c", "- a\n  - b\n    - c\n- d"] {
      for (before, after) in [(nil, 3.0), (3, nil), (3, 3)] as [(Double?, Double?)] {
        #expect(gaps(source, before, after).allSatisfy { abs($0 - 3 * em) < 0.01 }, "\(source)")
      }
    }
  }

  @Test(arguments: ["😀", "链", "e\u{301}"])
  func aStaticLayoutsHitFindsTheLinkUnderEitherHalf(_ character: String) throws {
    let source = "前[\(character)](https://a.com)文中文测试"
    for theme in [testTheme, body { $0 = .publication }] {
      let layout = layout(source, width: 46, theme)
      let line = try #require(texts(layout).first).lines[0]
      let left = line.origin.x + line.painted.x(at: 1)
      let right = line.origin.x + line.painted.x(at: 1 + character.utf16.count)
      let y = line.top + line.height / 2
      for part in [0.05, 0.25, 0.75, 0.95] {
        #expect(layout.hit(CGPoint(x: left + (right - left) * part, y: y)) == .link(url: "https://a.com"), "\(part)")
      }
      for x in [left - 2, right + 2] {
        guard case .text = layout.hit(CGPoint(x: x, y: y)) else {
          Issue.record("a hit beside the link is the link")
          continue
        }
      }
    }
  }

  @Test(arguments: ["![a](a.png \"A caption for test\")", "前文 ![a](a.png \"A caption for test\") 后文"])
  func trackingDoesNotReachCaptions(_ source: String) throws {
    let captions = { (ems: Double?) -> [CGSize] in
      let layout = self.layout(source, width: 240, self.body { $0.trackingEms = ems })
      return layout.laid.items.compactMap { if case .figure(let figure, _) = $0 { figure.caption?.size } else { nil } }
    }
    #expect(!captions(nil).isEmpty && captions(nil) == captions(0.1) && captions(nil) == captions(0))
  }

  @Test func rightToLeftTextIsNotStretched() throws {
    let source = String(repeating: "שלום עולם ", count: 12)
    let plain = try #require(texts(layout(source, width: 200, testTheme)).first)
    let styled = try #require(
      texts(
        layout(
          source, width: 200,
          body {
            $0 = .publication
            $0.lineBreaking = .lineByLine
          })
      ).first)
    #expect(plain.lines.map(\.range) == styled.lines.map(\.range))
    #expect(plain.lines.map(\.painted.width) == styled.lines.map(\.painted.width))
  }

  @Test func withoutAWidthNothingIsWrappedOrStretched() throws {
    let layout = layout(Self.mixed, width: nil, body { $0 = .publication })
    let text = try #require(texts(layout).first)
    #expect(text.lines.count == 1)
    #expect(text.lines[0].origin.x == 0)
  }

  @Test func anEditLaysOutAsAnew() {
    let theme = theme { $0 = .publication }
    let source = "# 标题\n\n" + Self.mixed + "\n\n- 列表项，一二三四五六七八九十\n\n> 引用"
    let at = (source as NSString).range(of: "排版").location
    let next = (source as NSString).replacingCharacters(in: NSRange(location: at, length: 0), with: "新")
    let edited = BlockLayout(MarkdownDocument(source), width: 240, theme: theme, layout: nil, resources: Resources())
    edited.update(to: MarkdownDocument(next), replacing: at..<at, delta: 1)
    let anew = BlockLayout(MarkdownDocument(next), width: 240, theme: theme, layout: nil, resources: Resources())
    #expect(edited.blockFrames == anew.blockFrames)
    let ranges = { (l: BlockLayout) in l.pieces.flatMap { $0.laid.caretTexts.flatMap { $0.lines.map(\.range) } } }
    #expect(ranges(edited) == ranges(anew))
  }
}
