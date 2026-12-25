import CodeUI
import CoreGraphics
import CoreText
import Foundation
import MarkdownCore

/// A block with everything done that does not depend on the width it is laid out in: its text styled, its formulas
/// typeset, its code coloured. Never changed once made, so layouts of any width, on any thread, share it
final class PreparedBlock: @unchecked Sendable {
  indirect enum Content {
    case text(PreparedText)
    case quote(PreparedStack, bar: CGFloat, padding: CGFloat)
    case list(PreparedList)
    case code(PreparedCode)
    /// a diagram's source open for editing, the diagram under it
    case openDiagram(PreparedCode, PreparedDiagram?, gap: CGFloat)
    case diagram(PreparedDiagram)
    case math(PreparedMath)
    /// a formula's source open for editing, the formula under it, framed together
    case openMath(PreparedText, PreparedMath, padding: CGFloat)
    case table(PreparedTable)
    case rule
    case nothing
  }
  let content: Content
  init(_ content: Content) { self.content = content }
}

/// Blocks one under another, each with the gap before it (the first one's stays 0: its container's margins hold it)
struct PreparedStack {
  var blocks: [(gap: CGFloat, block: PreparedBlock)] = []
}

struct PreparedText {
  enum Align { case left, center, right }
  var display: DisplayText
  /// what its line boxes are measured by
  var style: InlineStyle
  /// a multiple of the style's size
  var lineHeight: CGFloat
  var align = Align.left
  /// text the caret moves through
  var caret = true
}

struct PreparedList {
  enum Marker {
    case checkbox(CGRect, checked: Bool, radius: CGFloat)
    /// set right against the item's text
    case number(PreparedText)
    case bullet(CGRect, kind: Int)
  }
  struct Item {
    var gap: CGFloat
    /// what is drawn beside its first line, a rect's place from the item's top and its text's left
    var marker: Marker
    /// where its text starts, from the list's left
    var inset: CGFloat
    /// one line: an item is never lower
    var least: CGFloat
    var children: PreparedStack
  }
  var items: [Item] = []
}

struct PreparedCode {
  struct Line {
    var text: PreparedText
    /// each shown character's advance, and its length in UTF-16 units
    var advances: [CGFloat]
    var units: [Int]
  }
  var lines: [Line]
  var wraps: Bool
  /// top and bottom, left and right
  var padding: (CGFloat, CGFloat)
  var radius: CGFloat
  /// where its body starts in the source
  var start: Int
}

struct PreparedDiagram {
  /// drawn as wide as it goes
  var natural: DiagramResult
  var source: String
  var renderer: DiagramRenderer
  var fonts: [String]
  var corner: Double

  /// The diagram for `width`: when it is wider, drawn again with a width limit in 40 px steps that turns it vertical
  /// (diagram.ts)
  func result(in width: CGFloat) -> DiagramResult {
    guard case .ok(let w, _, _, _) = natural, CGFloat(w) > width else { return natural }
    let step = 40
    let limited = renderer.diagram(
      source, fonts: fonts, maxWidth: max(step, Int(width) / step * step), cornerRadius: corner)
    if case .ok = limited { return limited }
    return natural
  }
}

enum PreparedMath {
  /// the formula and the tag at the right edge on its baseline
  case formula(MathPicture, tag: MathPicture?, size: CGFloat, color: Ink, baseline: CGFloat, height: CGFloat)
  /// its TeX, when it does not typeset
  case source(PreparedText, padding: CGFloat)
}

struct PreparedTable {
  var cells: [[PreparedText]]
  var columns: Int
  /// each column's natural (longest line) and least (longest word) content widths; nil when an image in a cell waits for
  /// the width
  var measures: (natural: [CGFloat], least: [CGFloat])?
  /// no column's content is narrower
  var minimum: CGFloat
  var given: MDLayoutInfo.Table?
  var padding: (CGFloat, CGFloat)
  var radius: CGFloat
  var leastTotal: CGFloat
  var caption: (gap: CGFloat, text: PreparedText, after: CGFloat)?

  func measured(in width: CGFloat) -> (natural: [CGFloat], least: [CGFloat]) {
    if let measures { return measures }
    return Self.measure(cells.map { $0.map { $0.display.laid(in: width) } }, columns: columns)
  }

  static func measure(_ cells: [[DisplayText]], columns: Int) -> (natural: [CGFloat], least: [CGFloat]) {
    var natural = [CGFloat](repeating: 0, count: columns)
    var least = natural
    for row in cells {
      for (c, d) in row.enumerated() {
        let one = CTLineCreateWithAttributedString(d.string)
        natural[c] = max(natural[c], CGFloat(CTLineGetTypographicBounds(one, nil, nil, nil)))
        least[c] = max(least[c], longestWord(d.string))
      }
    }
    return (natural, least)
  }

  /// the widest run between break opportunities: a table cell is never narrower (cells break only between words)
  private static func longestWord(_ s: NSAttributedString) -> CGFloat {
    let str = s.string as NSString
    var best: CGFloat = 0
    var start = 0
    func measure(_ r: NSRange) {
      guard r.length > 0 else { return }
      let l = CTLineCreateWithAttributedString(s.attributedSubstring(from: r))
      best = max(best, CGFloat(CTLineGetTypographicBounds(l, nil, nil, nil)))
    }
    for i in 0...str.length {
      let breakHere = i == str.length || [0x20, 0x09, 0x0A, 0x2028].contains(str.character(at: i))
      if breakHere {
        measure(NSRange(location: start, length: i - start))
        start = i + 1
      } else if str.character(at: i) >= 0x2E80 {
        // CJK text breaks between any two characters
        measure(NSRange(location: start, length: i - start))
        measure(NSRange(location: i, length: 1))
        start = i + 1
      }
    }
    return best
  }
}

/// What a Note's layouts keep from one to the next: an open diagram's last good picture, shown while its source does
/// not draw (a diagram being typed is mostly not one)
final class LayoutMemo: @unchecked Sendable {
  var diagrams: [Int: (result: DiagramResult, source: String)] = [:]
  /// an open formula block's last formula that typeset, by where its block starts
  var maths: [Int: MathPicture] = [:]
}

/// How many tables, code blocks, task items and images of each address there are before a block, in document order
struct BlockCounters: Equatable {
  var tables = 0
  var codes = 0
  var tasks = 0
  var images: [String: Int] = [:]
}

/// The space between blocks (markdown.css, gaps.ts)
struct BlockGaps {
  let m: MarkdownTheme.Metrics
  /// Mermaid blocks are drawn, not shown as code
  let diagrams: Bool

  init(_ typography: MarkdownTypography, _ resources: MarkdownResources) {
    m = typography.metrics
    diagrams = resources.diagrams != nil
  }

  /// How a block is spaced: a paragraph, a block spaced like one, or neither
  private enum Kind { case p, block, none }

  private func kind(_ b: MDBlock) -> Kind {
    switch b.kind {
    case .paragraph: .p
    case .list, .quote, .code, .table, .math: .block
    // a drawn diagram is a div (.mmd), which takes no paragraph gap (gaps.ts); one shown as its source is a code block
    case .mermaid: diagrams ? .none : .block
    default: .none
    }
  }

  /// a block's own margins (top, bottom)
  func margins(_ b: MDBlock) -> (CGFloat, CGFloat) {
    switch b.kind {
    case .heading(let l):
      let mm = m.headingMargins[min(5, max(0, l - 1))]
      return (CGFloat(mm[0]), CGFloat(mm[1]))
    case .list: return (CGFloat(m.listMargin), CGFloat(m.listMargin))
    case .quote: return (CGFloat(m.quoteMargin), CGFloat(m.quoteMargin))
    case .code: return (CGFloat(m.codeMargin), CGFloat(m.codeMargin))
    // a drawn diagram's margin (.mmd); one shown as its source is a code block
    case .mermaid: return diagrams ? (4, 4) : (CGFloat(m.codeMargin), CGFloat(m.codeMargin))
    case .table: return (CGFloat(m.tableMargin), CGFloat(m.tableMargin))
    case .rule: return (CGFloat(m.ruleMargin), CGFloat(m.ruleMargin))
    default: return (0, 0)
    }
  }

  /// The space between two neighbouring blocks: their margins collapse into the larger, and a paragraph next to a
  /// paragraph or a block gets the paragraph gap
  func gap(after p: MDBlock, before b: MDBlock) -> CGFloat {
    let (mt, _) = margins(b)
    let (_, mb) = margins(p)
    let pk = kind(p)
    let k = kind(b)
    if pk == .p && k == .block {
      // .md-gap on a block after a paragraph: its top margin is the gap, half an em of its own text (a code block's is
      // the code's), in place of its own margin
      let em = { if case .code = b.kind { CGFloat(m.codeSize) } else { m.em(1) } }()
      return max(mb, em * CGFloat(m.paragraphGap))
    }
    let paragraphGap = (pk == .p && k == .p) || (pk == .block && k == .p) ? m.em(m.paragraphGap) : 0
    return max(mb, mt, paragraphGap)
  }

  /// The space between two blocks of a list item
  func itemGap(after p: MDBlock, before b: MDBlock) -> CGFloat {
    let pk = kind(p)
    let k = kind(b)
    let gap = (pk == .p && k != .none) || (pk == .block && k == .p) ? m.em(m.paragraphGap) : 0
    return max(margins(p).1, margins(b).0, gap)
  }
}

/// Prepares blocks in document order
struct BlockPreparer {
  let typography: MarkdownTypography
  let resources: MarkdownResources
  /// widths and heights set by hand, which code blocks wrap
  let info: MDLayoutInfo?
  /// blocks keep no source of their own: an HTML block's text is its range of the document
  let source: String
  /// the caret, whose constructs show their markers (editing); nil: nowhere
  let head: Int?
  /// what the Note's layouts remember between them (the last diagram that drew, by where its block starts)
  let memo: LayoutMemo?
  var counters: BlockCounters
  let gaps: BlockGaps
  /// how deep in quotes and list items the block being prepared is
  private var nesting = 0
  private var m: MarkdownTheme.Metrics { typography.metrics }

  init(
    typography: MarkdownTypography, resources: MarkdownResources, info: MDLayoutInfo?, source: String,
    head: Int? = nil, memo: LayoutMemo? = nil, counters: BlockCounters = BlockCounters()
  ) {
    self.typography = typography
    self.resources = resources
    self.info = info
    self.source = source
    self.head = head
    self.memo = memo
    self.counters = counters
    gaps = BlockGaps(typography, resources)
  }

  mutating func top(_ b: MDBlock) -> PreparedBlock {
    let body = InlineStyle(
      families: typography.fonts.body, size: m.em(1), weight: m.bodyWeight, color: Ink(.ink),
      kern: CGFloat(m.tracking))
    return block(b, style: body)
  }

  private mutating func stack(_ blocks: [MDBlock], style: InlineStyle) -> PreparedStack {
    var out = PreparedStack()
    var prev: MDBlock?
    for b in blocks {
      out.blocks.append((prev.map { gaps.gap(after: $0, before: b) } ?? 0, block(b, style: style)))
      prev = b
    }
    return out
  }

  private func holdsHead(_ b: MDBlock) -> Bool {
    head.map { $0 >= b.range.lowerBound && $0 <= b.range.upperBound } ?? false
  }

  private mutating func block(_ b: MDBlock, style: InlineStyle) -> PreparedBlock {
    PreparedBlock(content(b, style: style))
  }

  private mutating func content(_ b: MDBlock, style: InlineStyle) -> PreparedBlock.Content {
    switch b.kind {
    case .paragraph:
      guard let t = b.inlineText else { return .nothing }
      // centred (render.ts md-psized): a paragraph with a narrowed image anywhere, one that is only an image at the top
      let images = b.inlines.compactMap { i -> MDImage? in
        if case .atom(.image(let img)) = i.kind { return img }
        return nil
      }
      let alone =
        nesting == 0 && images.count == 1 && b.inlines.count == 1
        && t.string.trimmingCharacters(in: .whitespaces).utf16.count == b.inlines[0].range.count
      let centred = alone || images.contains { $0.width != nil }
      return .text(
        text(
          t, b.inlines, style: style, lineHeight: CGFloat(m.lineHeight),
          align: centred || (m.center && nesting == 0) ? .center : .left))
    case .heading(let level):
      guard let t = b.inlineText else { return .nothing }
      let l = min(5, max(0, level - 1))
      var s = style
      s.families = typography.fonts.headings[min(l, typography.fonts.headings.count - 1)]
      s.size = m.em(m.headingSizes[l])
      s.weight = m.headingWeight
      if l == 0 { s.kern = s.size * CGFloat(m.h1Tracking) }
      s.color = Ink(.heading(style.color.role), alpha: style.color.alpha)
      return .text(
        text(
          t, b.inlines, style: s, lineHeight: CGFloat(m.headingLineHeights[l]),
          align: m.center && nesting == 0 ? .center : .left))
    case .quote(let children):
      var s = style
      s.color = Ink(.ink2)
      nesting += 1
      defer { nesting -= 1 }
      return .quote(stack(children, style: s), bar: CGFloat(m.quoteBar), padding: CGFloat(m.quotePadding))
    case .list(let list):
      return .list(self.list(list, style: style))
    case .code(let language, let body):
      return .code(code(body: body, language: language, b))
    case .mermaid(let body):
      return mermaid(body: body, b)
    case .math(let latex):
      guard holdsHead(b) else { return .math(math(latex, style: style)) }
      // the caret in it (editor/mathblock.ts): its TeX in the code font, the caret moving through it, and the formula
      // drawn under it as it types, the two framed
      let body = MarkdownEditing.mathBody(b, source as NSString)
      var s = style
      s.families = typography.fonts.mono
      s.size = m.em(m.inlineCodeSize)
      s.color = Ink(.ink2)
      let tex = MDText(string: sourceText(body), offsets: Array(body.lowerBound...body.upperBound))
      return .openMath(
        text(tex, [], style: s, lineHeight: CGFloat(m.lineHeight)),
        math(latex, style: style, keep: b.range.lowerBound), padding: 6)
    case .table(let t):
      return table(t, style: style)
    case .rule:
      return .rule
    case .html:
      // shown as its source: faint, in the code font
      var s = style
      s.families = typography.fonts.mono
      s.size = m.em(m.htmlSize)
      s.color = Ink(.ink3)
      let raw = MDText(string: sourceText(b.range), offsets: Array(b.range.lowerBound...b.range.upperBound))
      return .text(text(raw, [], style: s, lineHeight: CGFloat(m.lineHeight)))
    }
  }

  /// where the line holding a source offset starts, back over the spaces and tabs before it
  private func lineHead(_ q: Int) -> Int {
    let ns = source as NSString
    var a = q
    while a > 0, ns.character(at: a - 1) == 0x20 || ns.character(at: a - 1) == 0x09 { a -= 1 }
    return a
  }

  private func sourceText(_ r: Range<Int>) -> String {
    (source as NSString).substring(with: NSRange(location: r.lowerBound, length: r.count))
  }

  // MARK: text

  /// text of the document: its images are counted, and the caret opens what it is in
  private mutating func text(
    _ text: MDText, _ inlines: [MDInline], style: InlineStyle, lineHeight: CGFloat, align: PreparedText.Align = .left
  ) -> PreparedText {
    var ib = InlineBuilder(typography: typography, resources: resources, imageCounts: counters.images)
    ib.head = head
    let d = ib.build(text, inlines, style)
    counters.images = ib.imageCounts
    return PreparedText(display: d, style: style, lineHeight: lineHeight, align: align)
  }

  /// text of the layout's own (a list number, a formula's TeX in its place): the caret does not stand in it
  private func label(_ s: String, at source: Int, style: InlineStyle) -> DisplayText {
    var ib = InlineBuilder(typography: typography, resources: resources)
    return ib.build(MDText(string: s, offsets: Array(repeating: source, count: s.utf16.count + 1)), [], style)
  }

  // MARK: lists

  private mutating func list(_ list: MDList, style: InlineStyle, depth: Int = 0) -> PreparedList {
    // a list mixing task items and other items is two lists or more in the editor (TipTap's task list holds only task
    // items): each run of one kind is a list of its own, with its own indent, a list's margins between them
    var groups: [[MDListItem]] = []
    for item in list.items {
      if let last = groups.last?.last, (last.checked == nil) == (item.checked == nil) {
        groups[groups.count - 1].append(item)
      } else {
        groups.append([item])
      }
    }
    var out = PreparedList()
    var first = 0
    for (i, group) in groups.enumerated() {
      var marker = list.marker
      if groups.count > 1 {
        if case .ordered(let start, let d) = marker { marker = .ordered(start: start + first, delimiter: d) }
        if group[0].checked != nil { marker = .task } else if case .task = marker { marker = .bullet("-") }
      }
      var items = self.items(group, marker: marker, style: style, depth: depth)
      if i > 0, !items.isEmpty { items[0].gap = CGFloat(m.listMargin) }
      out.items += items
      first += group.count
    }
    return out
  }

  private mutating func items(_ list: [MDListItem], marker: MDList.Marker, style: InlineStyle, depth: Int)
    -> [PreparedList.Item]
  {
    nesting += 1
    defer { nesting -= 1 }
    let task = {
      if case .task = marker { return true }
      return list.contains { $0.checked != nil }
    }()
    let indent = task ? CGFloat(m.taskIndent) : m.em(m.listIndent)
    let line = CGFloat(m.lineHeight) * style.size
    var out: [PreparedList.Item] = []
    var gap: CGFloat = 0
    for (i, item) in list.enumerated() {
      if let checked = item.checked {
        // the box, as tall as the first line, then the text after a gap
        let box = CGFloat(m.taskBox)
        let inset = indent + box + CGFloat(m.taskGap)
        counters.tasks += 1
        var s = style
        if checked {
          s.color = Ink(.ink3)
          s.strike = Ink(.ink3).alpha(0.6)
        }
        out.append(
          .init(
            gap: gap,
            marker: .checkbox(
              CGRect(x: indent - inset, y: (line - box) / 2, width: box, height: box), checked: checked,
              radius: CGFloat(m.taskBoxRadius)),
            inset: inset, least: line, children: stack(item.children, style: s)))
        gap = 0
        continue
      }
      // the marker sits outside the item's box, in the faint ink: a number right-aligned against the item with a
      // space after it, a bullet as Chrome draws one (a disc, then a ring, then a square): sized and placed from the
      // font's ascent in whole pixels (LayoutNG's ListMarker: width (a·2/3 + 1)/2, its left a·2/3 + 7 before the
      // item, its top 3(a − a·2/3)/2 below the ascent's)
      let mark: PreparedList.Marker
      if case .ordered(let start, _) = marker {
        var ms = style
        ms.color = Ink(.ink3)
        mark = .number(
          PreparedText(
            display: label("\(start + i). ", at: item.markerRange.lowerBound, style: ms), style: style,
            lineHeight: CGFloat(m.lineHeight), caret: false))
      } else {
        let font = FontBook.font(style.families, size: style.size, weight: 400)
        let base = FontBook.baseline(font, lineHeight: line)
        let a = Int(FontBook.ascentDescent(font).0)
        let dia = CGFloat((a * 2 / 3 + 1) / 2)
        mark = .bullet(
          CGRect(
            x: -CGFloat(a * 2 / 3 + 7), y: base - CGFloat(a) + CGFloat(3 * (a - a * 2 / 3) / 2), width: dia,
            height: dia),
          kind: depth % 3)
      }
      var children = PreparedStack()
      var prev: MDBlock?
      for c in item.children {
        let before = prev.map { gaps.itemGap(after: $0, before: c) } ?? 0
        if case .list(let sub) = c.kind {
          children.blocks.append((before, PreparedBlock(.list(self.list(sub, style: style, depth: depth + 1)))))
        } else {
          children.blocks.append((before, block(c, style: style)))
        }
        prev = c
      }
      out.append(.init(gap: gap, marker: mark, inset: indent, least: line, children: children))
      // the last child's bottom margin collapses through the item into the gap before the next one (the last item's
      // collapses with the list's own)
      gap = item.children.last.map { gaps.margins($0).1 } ?? 0
    }
    return out
  }

  // MARK: code

  private mutating func code(body: Range<Int>, language: String?, _ b: MDBlock) -> PreparedCode {
    let wraps = info?.wrap?.contains(counters.codes) ?? false
    counters.codes += 1
    // what is shown: the body's source, or its code without what is not code (b.code), whose units say where they are
    let code = b.code
    let text = code?.string ?? sourceText(body)
    let lines = text.components(separatedBy: "\n")
    let tokens = language.flatMap { resources.highlight(lines: lines, language: $0) }
    // code blocks keep the code font's ligatures, as the page's code editor draws them (prose turns them off)
    let mono = typography.fonts.mono
    let size = CGFloat(m.codeSize)
    let style = InlineStyle(
      families: mono, size: size, weight: 400, color: Ink(.code(nil)), mono: true, ligatures: true)
    let attributes = InlineBuilder(typography: typography, resources: resources).attributes(style)
    let italic = FontBook.font(mono, size: size, weight: 400, italic: true, ligatures: true)
    let keyword = typography.keywordWeight.map { FontBook.font(mono, size: size, weight: $0, ligatures: true) }
    let regular = FontBook.font(mono, size: size, weight: 400, ligatures: true)
    let lh = CGFloat(m.codeLineHeight)
    // laid out as code is (CodeLines): tabs to their stops, a wrapped line cut where its characters reach the width
    let cm = CodeLineMetrics(
      row: lh, fold: 0, padLeft: 0, numberGap: 0, padRight: 0, charWidth: CodeDraw.width("0", CodeFont(regular)),
      font: CodeFont(regular))
    var out: [PreparedCode.Line] = []
    var lineStart = body.lowerBound
    var unit = 0
    for (i, line) in lines.enumerated() {
      // the source offset of the line's unit k (k = its length: where the line ends)
      let first = unit
      let at: (Int) -> Int = { k in code.map { $0.offsets[first + k] } ?? lineStart + k }
      // the line with its tabs as spaces: each display unit's source, and each source column's display column
      var shown = ""
      var toSource: [Int] = []
      var ends: [Int] = []
      var column = [Int](repeating: 0, count: line.utf16.count + 1)
      var advances: [CGFloat] = []
      var su = 0
      for ch in line {
        let units = ch.utf16.count
        for k in 0..<units { column[su + k] = toSource.count }
        if ch == "\t" {
          let n = cm.tabWidth - advances.count % cm.tabWidth
          shown += String(repeating: " ", count: n)
          toSource += Array(repeating: at(su), count: n)
          ends += Array(repeating: at(su) + 1, count: n)
          advances += Array(repeating: cm.charWidth, count: n)
        } else {
          shown.append(ch)
          toSource += (0..<units).map { at(su + $0) }
          ends += (0..<units).map { at(su + $0) + 1 }
          advances.append(CodeLines.advance(ch, cm))
        }
        su += units
      }
      column[su] = toSource.count
      let attr = NSMutableAttributedString(string: shown, attributes: attributes)
      // the tokens at the columns shown (a tab is its spaces): each kind's colour, keywords' weight, comments' italic
      for t in tokens?[safe: i] ?? [] {
        guard let kind = MarkdownTokenKind(rawValue: t.style), t.columns.upperBound < column.count else { continue }
        let from = column[t.columns.lowerBound]
        let range = NSRange(location: from, length: column[t.columns.upperBound] - from)
        guard range.length > 0 else { continue }
        attr.addAttribute(Attr.ink, value: Ink(.code(kind)), range: range)
        let font: CTFont? =
          switch kind {
          case .keyword, .operator: keyword
          case .comment: typography.italicComments ? italic : nil
          default: nil
          }
        if let font {
          attr.addAttribute(NSAttributedString.Key(kCTFontAttributeName as String), value: font, range: range)
        }
      }
      var d = DisplayText()
      d.string = attr
      d.toSource = toSource
      d.sourceEnds = ends
      d.endSource = at(su)
      // the line's source starts where its indent does, which is not shown: a caret there shows at its start
      if let code { d.startSource = i == 0 ? lineHead(at(0)) : code.offsets[first - 1] + 1 }
      unit += su + 1
      lineStart += su + 1
      out.append(
        .init(
          text: PreparedText(display: d, style: style, lineHeight: lh), advances: advances,
          units: wraps ? shown.map { $0.utf16.count } : []))
    }
    return PreparedCode(
      lines: out, wraps: wraps, padding: (CGFloat(m.codePadding[0]), CGFloat(m.codePadding[1])),
      radius: CGFloat(m.codeRadius), start: body.lowerBound)
  }

  // MARK: diagrams

  /// a Mermaid diagram; its source as a code block when it does not draw, or with the caret in it: then the diagram is
  /// under it, the last one that drew kept while the source does not
  private mutating func mermaid(body: Range<Int>, _ b: MDBlock) -> PreparedBlock.Content {
    let open = holdsHead(b)
    let code = open ? self.code(body: body, language: "mermaid", b) : nil
    var diagram: PreparedDiagram?
    if let r = resources.diagrams {
      let src = b.code?.string ?? sourceText(body)
      // pele's node corners: half the web page's --md-radius (markdown.css .mmd --pele-radius)
      let corner = m.radius / 2
      var natural = r.diagram(src, fonts: typography.fonts.body, maxWidth: nil, cornerRadius: corner)
      var drawn = src
      if case .ok = natural {
        memo?.diagrams[b.range.lowerBound] = (natural, src)
      } else if open, let last = memo?.diagrams[b.range.lowerBound] {
        natural = last.result
        drawn = last.source
      }
      if case .ok = natural {
        diagram = PreparedDiagram(
          natural: natural, source: drawn, renderer: r, fonts: typography.fonts.body, corner: corner)
      }
    }
    if let code { return .openDiagram(code, diagram, gap: CGFloat(m.codeMargin)) }
    return diagram.map { .diagram($0) } ?? .code(self.code(body: body, language: "mermaid", b))
  }

  // MARK: formula blocks

  /// `keep`: an open block's place, whose last formula that typeset stays (faded) while its TeX does not
  private func math(_ latex: String, style: InlineStyle, keep: Int? = nil) -> PreparedMath {
    // .math pads 2px above and below and the formula's display margin is 2px more (markdown.css)
    let pad: CGFloat = 4
    let size = style.size * 1.08
    let (body, tag) = MathTag.split(latex)
    var result = resources.math.map { $0.typeset(body, display: true, preamble: resources.mathPreamble) }
    var faded = false
    if let keep {
      if case .ok(let pic) = result {
        memo?.maths[keep] = pic
      } else if let last = memo?.maths[keep] {
        result = .ok(last)
        faded = true
      }
    }
    if let tex = resources.math, case .ok(let pic) = result {
      // KaTeX's formula is one line of .katex (line-height 1.2): at least the boxes Chrome gives the line's text, each
      // font's hhea ascent and descent rounded to whole pixels with the rest of the line height split evenly, of
      // KaTeX_Main and, when the formula has a letter, KaTeX_Math
      func line(_ ascent: CGFloat, _ descent: CGFloat) -> (CGFloat, CGFloat) {
        let (a, d) = ((ascent * size).rounded(), (descent * size).rounded())
        let half = (1.2 * size - a - d) / 2
        return (a + half, d + half)
      }
      var (lineAbove, lineBelow) = line(0.903, 0.272)
      if MathTag.hasLetter(body) {
        let m = line(0.717, 0.218)
        (lineAbove, lineBelow) = (max(lineAbove, m.0), max(lineBelow, m.1))
      }
      let above = max(CGFloat(pic.baseline) * size, lineAbove)
      let h = above + max(CGFloat(pic.height - pic.baseline) * size, lineBelow)
      var right: MathPicture?
      if let tag, case .ok(let t) = tex.typeset(tag, display: false, preamble: resources.mathPreamble) { right = t }
      return .formula(
        pic, tag: right, size: size, color: faded ? style.color.alpha(0.4) : style.color, baseline: pad + above,
        height: pad + h + pad)
    }
    var s = style
    s.families = typography.fonts.mono
    s.size = m.em(m.inlineCodeSize)
    s.color = Ink(.ink2)
    return .source(
      PreparedText(
        display: label(latex, at: 0, style: s), style: s, lineHeight: CGFloat(m.lineHeight), align: .center,
        caret: false),
      padding: pad)
  }

  // MARK: tables

  private mutating func table(_ t: MDTable, style: InlineStyle) -> PreparedBlock.Content {
    let given = info?.tables?[safe: counters.tables] ?? nil
    counters.tables += 1
    let columns = t.rows.map(\.count).max() ?? 0
    guard columns > 0 else { return .nothing }
    var cells: [[PreparedText]] = []
    for (r, row) in t.rows.enumerated() {
      var s = style
      s.size = m.em(m.tableSize)
      if r == 0 { s.weight = m.headingWeight }
      cells.append(
        (0..<columns).map { c in
          // each column's alignment (:-- :-: --:), its header too (td and th take the align attribute)
          let align: PreparedText.Align =
            switch c < t.align.count ? t.align[c] : .none {
            case .center: .center
            case .right: .right
            default: .left
            }
          guard c < row.count else {
            return PreparedText(
              display: DisplayText(), style: s, lineHeight: CGFloat(m.lineHeight), align: align, caret: false)
          }
          return text(row[c].text, row[c].inlines, style: s, lineHeight: CGFloat(m.lineHeight), align: align)
        })
    }
    var caption: (gap: CGFloat, text: PreparedText, after: CGFloat)?
    if let cap = t.caption {
      var cs = style
      cs.size = m.em(m.captionSize)
      cs.color = Ink(.ink2)
      caption = (
        CGFloat(m.captionMargin[0]),
        text(cap.text, cap.inlines, style: cs, lineHeight: CGFloat(m.captionLineHeight), align: .center),
        // the caption's margin below meets the figure's own below it (.md-tfig) and they collapse into the larger
        max(0, CGFloat(m.captionMargin[1] - m.tableMargin))
      )
    }
    let waits = cells.contains { $0.contains { $0.display.pending } }
    return .table(
      PreparedTable(
        cells: cells, columns: columns,
        measures: waits ? nil : PreparedTable.measure(cells.map { $0.map(\.display) }, columns: columns),
        minimum: 2 * m.em(m.tableSize), given: given, padding: (CGFloat(m.cellPadding[0]), CGFloat(m.cellPadding[1])),
        radius: CGFloat(m.tableRadius), leastTotal: CGFloat(m.tableMinWidth), caption: caption))
  }
}
