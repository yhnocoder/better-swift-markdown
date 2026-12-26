import CodeUI
import CoreGraphics
import CoreText
import Foundation
import MarkdownCore

final class PreparedBlock: @unchecked Sendable {
  indirect enum Content {
    case text(PreparedText)
    case quote(PreparedStack, bar: CGFloat, padding: CGFloat)
    case list(PreparedList)
    case code(PreparedCode)
    case openDiagram(PreparedCode, PreparedDiagram?, gap: CGFloat)
    case diagram(PreparedDiagram)
    case math(PreparedMath)
    case openMath(PreparedText, PreparedMath, padding: CGFloat)
    case table(PreparedTable)
    case rule
    case nothing
  }
  let content: Content
  let source: Range<Int>

  init(_ content: Content, source: Range<Int>) {
    self.content = content
    self.source = source
  }
}

struct PreparedStack {
  var blocks: [(gapBefore: CGFloat, block: PreparedBlock)] = []
}

struct PreparedText {
  enum Role {
    case body, heading, figure, caption
  }
  var display: DisplayText
  var style: InlineStyle
  var lineHeightRatio: CGFloat
  var setting = LineSetting()
  var holdsCaret = true
  var role = Role.body

  func laid(in width: CGFloat?, shareOf body: CGFloat?, limits: ImageLimits? = nil) -> PreparedText {
    var out = self
    out.display = display.laid(in: width, shareOf: body, limits: limits)
    return out
  }
}

struct PreparedList {
  enum Marker {
    case checkbox(CGRect, checked: Bool, radius: CGFloat)
    case number(PreparedText)
    case bullet(CGRect, kind: Int)
  }
  struct Item {
    var gapBefore: CGFloat
    var marker: Marker
    var textInset: CGFloat
    var minimumHeight: CGFloat
    var children: PreparedStack
  }
  var items: [Item] = []
}

struct PreparedCode {
  struct Line {
    var text: PreparedText
    var characterAdvances: [CGFloat]
    var characterUTF16Lengths: [Int]
  }
  var lines: [Line]
  var wraps: Bool
  var padding: (vertical: CGFloat, horizontal: CGFloat)
  var radius: CGFloat
  var bodyStart: Int
}

struct PreparedDiagram {
  var natural: DiagramResult
  var source: String
  var renderer: DiagramRenderer
  var fonts: [String]
  var nodeCornerRadius: Double
  var maximumSize: CGSize?

  private static let widthLimitStep = 40

  func preferredScale(of size: CGSize) -> CGFloat {
    guard let maximumSize, size.width > 0, size.height > 0 else { return 1 }
    return min(1, maximumSize.width / size.width, maximumSize.height / size.height)
  }

  func result(in width: CGFloat?) -> DiagramResult {
    guard let width, case .ok(let w, _, _, _) = natural, CGFloat(w) > width else { return natural }
    let step = Self.widthLimitStep
    let limited = renderer.diagram(
      source, fonts: fonts, maxWidth: max(step, Int(width) / step * step), cornerRadius: nodeCornerRadius)
    if case .ok = limited { return limited }
    return natural
  }
}

enum PreparedMath {
  case formula(SizedFormula, hasLetters: Bool, color: Ink, padding: CGFloat)
  case source(PreparedText, padding: CGFloat)
}

struct PreparedTable {
  var cells: [[PreparedText]]
  var columns: Int
  var contentWidths: ContentWidths
  var narrowestContent: CGFloat
  var sizesSetByHand: MDLayoutInfo.Table?
  var cellPadding: (vertical: CGFloat, horizontal: CGFloat)
  var radius: CGFloat
  var narrowestTable: CGFloat
  var caption: (gapBefore: CGFloat, text: PreparedText, gapAfter: CGFloat)?

  enum ContentWidths {
    case known(ColumnContentWidths)
    case dependOnTableWidth
  }

  static let narrowestColumnSetByHand: Double = 25

  func contentWidths(in width: CGFloat?) -> ColumnContentWidths {
    switch contentWidths {
    case .known(let widths): return widths
    case .dependOnTableWidth:
      let laid = { (body: CGFloat?) in cells.map { $0.map { $0.display.laid(in: width, shareOf: body) } } }
      return ColumnContentWidths(lines: laid(width), words: laid(nil), columns: columns)
    }
  }
}

struct ColumnContentWidths {
  private(set) var longestLines: [CGFloat]
  private(set) var longestWords: [CGFloat]

  init(lines: [[DisplayText]], words: [[DisplayText]], columns: Int) {
    longestLines = Self.widest(lines, columns) {
      CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString($0), nil, nil, nil))
    }
    longestWords = Self.widest(words, columns, by: Self.longestWord)
  }

  private static func widest(_ cells: [[DisplayText]], _ columns: Int, by width: (NSAttributedString) -> CGFloat)
    -> [CGFloat]
  {
    var out = [CGFloat](repeating: 0, count: columns)
    for row in cells {
      for (c, cell) in row.enumerated() { out[c] = max(out[c], width(cell.string)) }
    }
    return out
  }

  private static func breaksOnEitherSide(_ unit: unichar) -> Bool {
    let firstCJKUnit: unichar = 0x2E80
    return unit >= firstCJKUnit
  }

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
      let isWordEnd = i == str.length || [0x20, 0x09, 0x0A, 0x2028].contains(str.character(at: i))
      if isWordEnd {
        measure(NSRange(location: start, length: i - start))
        start = i + 1
      } else if breaksOnEitherSide(str.character(at: i)) {
        measure(NSRange(location: start, length: i - start))
        measure(NSRange(location: i, length: 1))
        start = i + 1
      }
    }
    return best
  }
}

struct FigureStyle {
  var maximumSize: CGSize?
  var captionPrefix: CaptionPrefix?
}

struct BlockCounters: Equatable {
  var tables = 0
  var codes = 0
  var tasks = 0
  var images: [String: Int] = [:]
}

enum TextContext {
  case body, list, quote
}

extension ParagraphStyles {
  subscript(context: TextContext) -> ParagraphStyle {
    switch context {
    case .body: body
    case .list: list
    case .quote: quote
    }
  }
}

struct BlockGaps {
  private let m: MarkdownTheme.Metrics
  private let drawsDiagrams: Bool
  private let givenSpaces: GivenSpaces?
  private static let drawnDiagramMargin: CGFloat = 4

  private struct GivenSpace {
    var before: CGFloat?
    var after: CGFloat?

    init(_ style: ParagraphStyle = ParagraphStyle(), fontSize: CGFloat = 0) {
      before = style.spaceBeforeEms.map { CGFloat($0) * fontSize }
      after = style.spaceAfterEms.map { CGFloat($0) * fontSize }
    }
  }

  init(_ typography: MarkdownTypography, _ resources: MarkdownResources) {
    m = typography.metrics
    drawsDiagrams = resources.diagrams != nil
    givenSpaces = typography.paragraphs.givesSpace ? GivenSpaces(typography) : nil
  }

  private struct GivenSpaces {
    private let body, list, quote: GivenSpace
    private let headings: [GivenSpace]

    init(_ typography: MarkdownTypography) {
      let styles = typography.paragraphs
      let metrics = typography.metrics
      body = GivenSpace(styles.body, fontSize: metrics.em(1))
      list = GivenSpace(styles.list, fontSize: metrics.em(1))
      quote = GivenSpace(styles.quote, fontSize: metrics.em(1))
      headings = metrics.headingSizes.enumerated().map { level, size in
        GivenSpace(styles.heading(level + 1), fontSize: metrics.em(size))
      }
    }

    func space(_ b: MDBlock, in context: TextContext) -> GivenSpace {
      switch (b.kind, context) {
      case (.paragraph, .body): body
      case (.paragraph, .list): list
      case (.paragraph, .quote): quote
      case (.heading(let level), _): headings[min(5, max(0, level - 1))]
      default: GivenSpace()
      }
    }
  }

  struct ItemEdge {
    var given: CGFloat?
    var own: CGFloat = 0
  }

  struct Edges {
    fileprivate let spacing: Spacing
    fileprivate let margins: (top: CGFloat, bottom: CGFloat)
    fileprivate let fontSize: CGFloat
    fileprivate let given: (after: CGFloat?, before: CGFloat?)
    fileprivate let outerItems: (top: ItemEdge, bottom: ItemEdge)?
  }

  func edges(_ b: MDBlock, in context: TextContext = .body) -> Edges {
    let own = givenSpaces?.space(b, in: context)
    var given = (after: own?.after, before: own?.before)
    var outerItems: (top: ItemEdge, bottom: ItemEdge)?
    if case .list(let list) = b.kind {
      let (top, bottom) = (topEdge(of: list.items.first), bottomEdge(of: list.items.last))
      outerItems = (top, bottom)
      if case .list = context { given = (bottom.given, top.given) }
    }
    return Edges(
      spacing: spacing(b), margins: margins(b), fontSize: fontSize(b), given: given, outerItems: outerItems)
  }

  private func givenGap(after p: Edges, before b: Edges) -> CGFloat? {
    if let above = p.outerItems, let below = b.outerItems { return Self.givenGap(from: above.bottom, to: below.top) }
    guard p.given.after != nil || b.given.before != nil else { return nil }
    return max(p.given.after ?? p.margins.bottom, b.given.before ?? b.margins.top)
  }

  func bottomEdge(of item: MDListItem?) -> ItemEdge {
    guard let item, let last = item.children.last else { return ItemEdge() }
    let own = item.checked == nil ? margins(last).bottom : 0
    if case .list(let nested) = last.kind { return ItemEdge(given: bottomEdge(of: nested.items.last).given, own: own) }
    return ItemEdge(given: givenSpaces?.space(last, in: .list).after, own: own)
  }

  func topEdge(of item: MDListItem?) -> ItemEdge {
    guard let first = item?.children.first else { return ItemEdge() }
    if case .list(let nested) = first.kind { return topEdge(of: nested.items.first) }
    return ItemEdge(given: givenSpaces?.space(first, in: .list).before)
  }

  static func gap(from bottom: ItemEdge, to top: ItemEdge) -> CGFloat {
    max(bottom.given ?? bottom.own, top.given ?? top.own)
  }

  static func givenGap(from bottom: ItemEdge, to top: ItemEdge) -> CGFloat? {
    bottom.given == nil && top.given == nil ? nil : gap(from: bottom, to: top)
  }

  fileprivate enum Spacing { case paragraph, spacedLikeParagraph, ownMarginsOnly }

  private func spacing(_ b: MDBlock) -> Spacing {
    switch b.kind {
    case .paragraph: .paragraph
    case .list, .quote, .code, .table, .math: .spacedLikeParagraph
    case .mermaid: drawsDiagrams ? .ownMarginsOnly : .spacedLikeParagraph
    default: .ownMarginsOnly
    }
  }

  func margins(_ b: MDBlock) -> (top: CGFloat, bottom: CGFloat) {
    func both(_ v: Double) -> (CGFloat, CGFloat) { (CGFloat(v), CGFloat(v)) }
    switch b.kind {
    case .heading(let level):
      let margins = m.headingMargins[min(5, max(0, level - 1))]
      return (CGFloat(margins[0]), CGFloat(margins[1]))
    case .list: return both(m.listMargin)
    case .quote: return both(m.quoteMargin)
    case .code: return both(m.codeMargin)
    case .mermaid: return drawsDiagrams ? (Self.drawnDiagramMargin, Self.drawnDiagramMargin) : both(m.codeMargin)
    case .table: return both(m.tableMargin)
    case .rule: return both(m.ruleMargin)
    default: return (0, 0)
    }
  }

  private func fontSize(_ b: MDBlock) -> CGFloat {
    if case .code = b.kind { CGFloat(m.codeSize) } else { m.em(1) }
  }

  func gap(after p: MDBlock, before b: MDBlock, in context: TextContext = .body) -> CGFloat {
    gap(after: edges(p, in: context), before: edges(b, in: context))
  }

  func gap(after p: Edges, before b: Edges) -> CGFloat {
    if let given = givenGap(after: p, before: b) { return given }
    switch (p.spacing, b.spacing) {
    case (.paragraph, .spacedLikeParagraph):
      let gapInPlaceOfTopMargin = b.fontSize * CGFloat(m.paragraphGap)
      return max(p.margins.bottom, gapInPlaceOfTopMargin)
    case (.paragraph, .paragraph), (.spacedLikeParagraph, .paragraph):
      return max(collapsedMargins(p, b), m.em(m.paragraphGap))
    default:
      return collapsedMargins(p, b)
    }
  }

  func gapInListItem(after p: MDBlock, before b: MDBlock) -> CGFloat {
    let (p, b) = (edges(p, in: .list), edges(b, in: .list))
    if let given = givenGap(after: p, before: b) { return given }
    switch (p.spacing, b.spacing) {
    case (.paragraph, .paragraph), (.paragraph, .spacedLikeParagraph), (.spacedLikeParagraph, .paragraph):
      return max(collapsedMargins(p, b), m.em(m.paragraphGap))
    default:
      return collapsedMargins(p, b)
    }
  }

  private func collapsedMargins(_ p: Edges, _ b: Edges) -> CGFloat { max(p.margins.bottom, b.margins.top) }
}

enum ChromeListMarker {
  static func bulletFrame(font: CTFont, baseline: CGFloat) -> CGRect {
    let ascent = Int(FontBook.ascentDescent(font).0)
    let offset = ascent * 2 / 3
    let diameter = CGFloat((offset + 1) / 2)
    return CGRect(
      x: -CGFloat(offset + 7), y: baseline - CGFloat(ascent) + CGFloat(3 * (ascent - offset) / 2), width: diameter,
      height: diameter)
  }
}

struct KaTeXDisplayLine {
  static let fontScale: CGFloat = 1.08
  private static let lineHeightRatio: CGFloat = 1.2
  private static let mainFont: (ascent: CGFloat, descent: CGFloat) = (0.903, 0.272)
  private static let mathItalicFont: (ascent: CGFloat, descent: CGFloat) = (0.717, 0.218)

  private(set) var above: CGFloat
  private(set) var below: CGFloat

  init(_ picture: MathPicture, size: CGFloat, hasLetters: Bool) {
    above = CGFloat(picture.baseline) * size
    below = CGFloat(picture.height - picture.baseline) * size
    for font in hasLetters ? [Self.mainFont, Self.mathItalicFont] : [Self.mainFont] {
      let ascent = (font.ascent * size).rounded()
      let descent = (font.descent * size).rounded()
      let halfLeading = (Self.lineHeightRatio * size - ascent - descent) / 2
      above = max(above, ascent + halfLeading)
      below = max(below, descent + halfLeading)
    }
  }
}

struct BlockPreparer {
  let typography: MarkdownTypography
  let resources: MarkdownResources
  let info: MDLayoutInfo?
  let source: String
  let head: Int?
  let memo: LayoutMemo?
  var counters: BlockCounters
  var wrapsCode = false
  var figureStyle = FigureStyle()
  let gaps: BlockGaps
  private var nesting = 0
  private var context = TextContext.body
  private static let mathPadding: CGFloat = 4
  private static let openMathPadding: CGFloat = 6
  private static let outdatedFormulaOpacity = 0.4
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

  mutating func top(_ b: MDBlock) -> BlockLeaves {
    let body = InlineStyle(
      families: typography.fonts.body, size: m.em(1), weight: m.bodyWeight, color: Ink(.ink),
      kern: CGFloat(m.tracking))
    return BlockLeaves(block(b, style: body))
  }

  private mutating func stack(_ blocks: [MDBlock], style: InlineStyle) -> PreparedStack {
    var out = PreparedStack()
    var prev: MDBlock?
    for b in blocks {
      out.blocks.append((prev.map { gaps.gap(after: $0, before: b, in: context) } ?? 0, block(b, style: style)))
      prev = b
    }
    return out
  }

  private func holdsHead(_ b: MDBlock) -> Bool {
    head.map { $0 >= b.range.lowerBound && $0 <= b.range.upperBound } ?? false
  }

  private mutating func block(_ b: MDBlock, style: InlineStyle) -> PreparedBlock {
    PreparedBlock(content(b, style: style), source: b.range)
  }

  private mutating func content(_ b: MDBlock, style: InlineStyle) -> PreparedBlock.Content {
    switch b.kind {
    case .paragraph:
      guard let t = b.inlineText else { return .nothing }
      let paragraph = typography.paragraphs[context]
      return .text(
        text(
          t, b.inlines, style: tracked(style, by: paragraph), lineHeightRatio: lineHeight,
          setting: lineSetting(b, paragraph, fontSize: style.size), role: b.onlyImage == nil ? .body : .figure))
    case .heading(let level):
      guard let t = b.inlineText else { return .nothing }
      let l = min(5, max(0, level - 1))
      var s = style
      s.families = typography.fonts.headings[min(l, typography.fonts.headings.count - 1)]
      s.size = m.em(m.headingSizes[l])
      s.weight = m.headingWeight
      if l == 0 { s.kern = s.size * CGFloat(m.h1Tracking) }
      s.color = Ink(.heading(style.color.role), alpha: style.color.alpha)
      let paragraph = typography.paragraphs.heading(level)
      let alignment = paragraph.alignment ?? (m.center && nesting == 0 ? .center : .left)
      return .text(
        text(
          t, b.inlines, style: tracked(s, by: paragraph),
          lineHeightRatio: CGFloat(paragraph.lineHeight ?? m.headingLineHeights[l]),
          setting: LineSetting(paragraph, alignment: alignment, fontSize: s.size), role: .heading))
    case .quote(let children):
      var s = style
      s.color = Ink(.ink2)
      let outer = context
      nesting += 1
      context = .quote
      defer {
        nesting -= 1
        context = outer
      }
      return .quote(stack(children, style: s), bar: CGFloat(m.quoteBar), padding: CGFloat(m.quotePadding))
    case .list(let list):
      return .list(self.list(list, style: style))
    case .code(let language, let body):
      return .code(code(body: body, language: language, b))
    case .mermaid(let body):
      return mermaid(body: body, b)
    case .math(let latex):
      guard holdsHead(b) else { return .math(math(latex, style: style)) }
      let body = MarkdownEditing.mathBody(b, source as NSString)
      let s = sourceStyle(in: style, size: m.inlineCodeSize, color: .ink2)
      let tex = MDText(string: sourceText(body), offsets: Array(body.lowerBound...body.upperBound))
      return .openMath(
        text(tex, [], style: s, lineHeightRatio: CGFloat(m.lineHeight)),
        math(latex, style: style, openAt: b.range.lowerBound), padding: Self.openMathPadding)
    case .table(let t):
      return table(t, style: style)
    case .rule:
      return .rule
    case .html:
      let s = sourceStyle(in: style, size: m.htmlSize, color: .ink3)
      let raw = MDText(string: sourceText(b.range), offsets: Array(b.range.lowerBound...b.range.upperBound))
      return .text(text(raw, [], style: s, lineHeightRatio: CGFloat(m.lineHeight)))
    }
  }

  private var lineHeight: CGFloat { CGFloat(typography.paragraphs[context].lineHeight ?? m.lineHeight) }

  private func tracked(_ style: InlineStyle, by paragraph: ParagraphStyle) -> InlineStyle {
    guard let ems = paragraph.trackingEms else { return style }
    var s = style
    s.paragraphTracking = CGFloat(ems) * s.size
    return s
  }

  private func lineSetting(_ b: MDBlock, _ paragraph: ParagraphStyle, fontSize: CGFloat) -> LineSetting {
    let hasNarrowedImage = b.directImages.contains { $0.width != nil }
    let isFigure = b.onlyImage != nil && (nesting == 0 || hasNarrowedImage)
    if isFigure { return LineSetting(alignment: .center) }
    let isCentred = hasNarrowedImage || (nesting == 0 && m.center)
    return LineSetting(paragraph, alignment: paragraph.alignment ?? (isCentred ? .center : .left), fontSize: fontSize)
  }

  private func sourceStyle(in style: InlineStyle, size: Double, color: InkRole) -> InlineStyle {
    var s = style
    s.families = typography.fonts.mono
    s.size = m.em(size)
    s.color = Ink(color)
    return s
  }

  private func indentStart(before q: Int) -> Int {
    let ns = source as NSString
    var a = q
    while a > 0, ns.character(at: a - 1) == 0x20 || ns.character(at: a - 1) == 0x09 { a -= 1 }
    return a
  }

  private func sourceText(_ r: Range<Int>) -> String {
    (source as NSString).substring(with: NSRange(location: r.lowerBound, length: r.count))
  }

  private mutating func text(
    _ text: MDText, _ inlines: [MDInline], style: InlineStyle, lineHeightRatio: CGFloat,
    setting: LineSetting = LineSetting(), role: PreparedText.Role = .body
  ) -> PreparedText {
    var ib = InlineBuilder(typography: typography, resources: resources, imageCounts: counters.images)
    ib.head = head
    if role == .figure, nesting == 0 { ib.figureStyle = figureStyle }
    let d = ib.build(text, inlines, style)
    counters.images = ib.imageCounts
    return PreparedText(display: d, style: style, lineHeightRatio: lineHeightRatio, setting: setting, role: role)
  }

  private func generatedText(_ s: String, at source: Int, style: InlineStyle) -> DisplayText {
    var ib = InlineBuilder(typography: typography, resources: resources)
    return ib.build(MDText(string: s, offsets: Array(repeating: source, count: s.utf16.count + 1)), [], style)
  }

  private func splittingTaskItems(_ items: [MDListItem]) -> [[MDListItem]] {
    var groups: [[MDListItem]] = []
    for item in items {
      if let last = groups.last?.last, (last.checked == nil) == (item.checked == nil) {
        groups[groups.count - 1].append(item)
      } else {
        groups.append([item])
      }
    }
    return groups
  }

  private mutating func list(_ list: MDList, style: InlineStyle, depth: Int = 0) -> PreparedList {
    let groups = splittingTaskItems(list.items)
    var out = PreparedList()
    var first = 0
    for (i, group) in groups.enumerated() {
      var marker = list.marker
      if groups.count > 1 {
        if case .ordered(let start, let d) = marker { marker = .ordered(start: start + first, delimiter: d) }
        if group[0].checked != nil { marker = .task } else if case .task = marker { marker = .bullet("-") }
      }
      var items = self.items(group, marker: marker, style: style, depth: depth)
      if i > 0, !items.isEmpty {
        items[0].gapBefore =
          BlockGaps.givenGap(from: gaps.bottomEdge(of: groups[i - 1].last), to: gaps.topEdge(of: group[0]))
          ?? CGFloat(m.listMargin)
      }
      out.items += items
      first += group.count
    }
    return out
  }

  private mutating func items(_ list: [MDListItem], marker: MDList.Marker, style: InlineStyle, depth: Int)
    -> [PreparedList.Item]
  {
    let outer = context
    nesting += 1
    context = .list
    defer {
      nesting -= 1
      context = outer
    }
    let task = {
      if case .task = marker { return true }
      return list.contains { $0.checked != nil }
    }()
    let indent = task ? CGFloat(m.taskIndent) : m.em(m.listIndent)
    let line = lineHeight * style.size
    var out: [PreparedList.Item] = []
    var gapBefore: CGFloat = 0
    for (i, item) in list.enumerated() {
      let nextGap = BlockGaps.gap(from: gaps.bottomEdge(of: item), to: gaps.topEdge(of: list[safe: i + 1]))
      defer { gapBefore = nextGap }
      if let checked = item.checked {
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
            gapBefore: gapBefore,
            marker: .checkbox(
              CGRect(x: indent - inset, y: (line - box) / 2, width: box, height: box), checked: checked,
              radius: CGFloat(m.taskBoxRadius)),
            textInset: inset, minimumHeight: line, children: stack(item.children, style: s)))
        continue
      }
      let mark: PreparedList.Marker
      if case .ordered(let start, _) = marker {
        var ms = style
        ms.color = Ink(.ink3)
        mark = .number(
          PreparedText(
            display: generatedText("\(start + i). ", at: item.markerRange.lowerBound, style: ms), style: style,
            lineHeightRatio: lineHeight, holdsCaret: false))
      } else {
        let font = FontBook.font(style.families, size: style.size, weight: 400)
        let baseline = FontBook.baseline(font, lineHeight: line)
        mark = .bullet(ChromeListMarker.bulletFrame(font: font, baseline: baseline), kind: depth % 3)
      }
      var children = PreparedStack()
      var prev: MDBlock?
      for c in item.children {
        let before = prev.map { gaps.gapInListItem(after: $0, before: c) } ?? 0
        if case .list(let sub) = c.kind {
          children.blocks.append(
            (before, PreparedBlock(.list(self.list(sub, style: style, depth: depth + 1)), source: c.range)))
        } else {
          children.blocks.append((before, block(c, style: style)))
        }
        prev = c
      }
      out.append(
        .init(gapBefore: gapBefore, marker: mark, textInset: indent, minimumHeight: line, children: children))
    }
    return out
  }

  private mutating func code(body: Range<Int>, language: String?, _ b: MDBlock) -> PreparedCode {
    let wraps = wrapsCode || info?.wrap?.contains(counters.codes) ?? false
    counters.codes += 1
    let code = b.code
    let text = code?.string ?? sourceText(body)
    let lines = text.components(separatedBy: "\n")
    let tokens = language.flatMap { resources.highlight(lines: lines, language: $0) }
    let mono = typography.fonts.mono
    let size = CGFloat(m.codeSize)
    let style = InlineStyle(
      families: mono, size: size, weight: 400, color: Ink(.code(nil)), mono: true, ligatures: true)
    let attributes = InlineBuilder(typography: typography, resources: resources).attributes(style)
    let italic = FontBook.font(mono, size: size, weight: 400, italic: true, ligatures: true)
    let keyword = typography.keywordWeight.map { FontBook.font(mono, size: size, weight: $0, ligatures: true) }
    let regular = FontBook.font(mono, size: size, weight: 400, ligatures: true)
    let lh = CGFloat(m.codeLineHeight)
    let cm = CodeLineMetrics(
      row: lh, fold: 0, padLeft: 0, numberGap: 0, padRight: 0, charWidth: CodeDraw.width("0", CodeFont(regular)),
      font: CodeFont(regular))
    var out: [PreparedCode.Line] = []
    var lineStart = body.lowerBound
    var unit = 0
    for (i, line) in lines.enumerated() {
      let first = unit
      let at: (Int) -> Int = { k in code.map { $0.offsets[first + k] } ?? lineStart + k }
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
      if let code { d.startSource = i == 0 ? indentStart(before: at(0)) : code.offsets[first - 1] + 1 }
      unit += su + 1
      lineStart += su + 1
      out.append(
        .init(
          text: PreparedText(display: d, style: style, lineHeightRatio: lh), characterAdvances: advances,
          characterUTF16Lengths: wraps ? shown.map { $0.utf16.count } : []))
    }
    return PreparedCode(
      lines: out, wraps: wraps, padding: (CGFloat(m.codePadding[0]), CGFloat(m.codePadding[1])),
      radius: CGFloat(m.codeRadius), bodyStart: body.lowerBound)
  }

  private mutating func mermaid(body: Range<Int>, _ b: MDBlock) -> PreparedBlock.Content {
    let isOpen = holdsHead(b)
    let code = isOpen ? self.code(body: body, language: "mermaid", b) : nil
    var diagram: PreparedDiagram?
    if let r = resources.diagrams {
      let src = b.code?.string ?? sourceText(body)
      let nodeCornerRadius = m.radius / 2
      var natural = r.diagram(src, fonts: typography.fonts.body, maxWidth: nil, cornerRadius: nodeCornerRadius)
      var drawn = src
      if case .ok = natural {
        memo?.diagrams[b.range.lowerBound] = (natural, src)
      } else if isOpen, let last = memo?.diagrams[b.range.lowerBound] {
        natural = last.result
        drawn = last.source
      }
      if case .ok = natural {
        diagram = PreparedDiagram(
          natural: natural, source: drawn, renderer: r, fonts: typography.fonts.body,
          nodeCornerRadius: nodeCornerRadius, maximumSize: figureStyle.maximumSize)
      }
    }
    if let code { return .openDiagram(code, diagram, gap: CGFloat(m.codeMargin)) }
    return diagram.map { .diagram($0) } ?? .code(self.code(body: body, language: "mermaid", b))
  }

  private func math(_ latex: String, style: InlineStyle, openAt start: Int? = nil) -> PreparedMath {
    let size = style.size * KaTeXDisplayLine.fontScale
    let padding = Self.mathPadding
    let (body, tag) = MathTag.split(latex)
    guard let typesetter = resources.math,
      let formula = self.formula(body, typesetter, openAt: start)
    else {
      let s = sourceStyle(in: style, size: m.inlineCodeSize, color: .ink2)
      return .source(
        PreparedText(
          display: generatedText(latex, at: 0, style: s), style: s, lineHeightRatio: CGFloat(m.lineHeight),
          setting: LineSetting(alignment: .center), holdsCaret: false),
        padding: padding)
    }
    var tagPicture: MathPicture?
    if let tag, case .ok(let t) = typesetter.typeset(tag, display: false, preamble: resources.mathPreamble) {
      tagPicture = t
    }
    let sized = SizedFormula(
      formula: DisplayFormula(
        latex: body, typesetter: typesetter, preamble: resources.mathPreamble, picture: formula.picture,
        tag: tagPicture),
      size: size)
    return .formula(
      sized, hasLetters: MathTag.hasLetter(body),
      color: formula.isOutdated ? style.color.alpha(Self.outdatedFormulaOpacity) : style.color, padding: padding)
  }

  private func formula(_ body: String, _ typesetter: MathTypesetter, openAt start: Int?) -> (
    picture: MathPicture, isOutdated: Bool
  )? {
    if case .ok(let picture) = typesetter.typeset(body, display: true, preamble: resources.mathPreamble) {
      if let start { memo?.maths[start] = picture }
      return (picture, false)
    }
    return start.flatMap { memo?.maths[$0] }.map { ($0, true) }
  }

  private mutating func table(_ t: MDTable, style: InlineStyle) -> PreparedBlock.Content {
    let sizesSetByHand = info?.tables?[safe: counters.tables] ?? nil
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
          let alignment: ParagraphStyle.Alignment =
            switch c < t.align.count ? t.align[c] : .none {
            case .center: .center
            case .right: .right
            default: .left
            }
          let setting = LineSetting(alignment: alignment)
          guard c < row.count else {
            return PreparedText(
              display: DisplayText(), style: s, lineHeightRatio: CGFloat(m.lineHeight), setting: setting,
              holdsCaret: false)
          }
          return text(row[c].text, row[c].inlines, style: s, lineHeightRatio: CGFloat(m.lineHeight), setting: setting)
        })
    }
    var caption: (gapBefore: CGFloat, text: PreparedText, gapAfter: CGFloat)?
    if let cap = t.caption {
      var cs = style
      cs.size = m.em(m.captionSize)
      cs.color = Ink(.ink2)
      var words = text(
        cap.text, cap.inlines, style: cs, lineHeightRatio: CGFloat(m.captionLineHeight),
        setting: LineSetting(alignment: .center), role: .caption)
      if let prefix = figureStyle.captionPrefix {
        let ib = InlineBuilder(typography: typography, resources: resources)
        words.display = words.display.following(ib.prefix(prefix, style: cs))
      }
      let marginLeftToCaption = CGFloat(m.captionMargin[1] - m.tableMargin)
      caption = (
        CGFloat(m.captionMargin[0]),
        words,
        max(0, marginLeftToCaption)
      )
    }
    let displays = cells.map { $0.map(\.display) }
    let dependsOnTableWidth = cells.contains { $0.contains { $0.display.dependsOnWidth } }
    return .table(
      PreparedTable(
        cells: cells, columns: columns,
        contentWidths: dependsOnTableWidth
          ? .dependOnTableWidth : .known(ColumnContentWidths(lines: displays, words: displays, columns: columns)),
        narrowestContent: 2 * m.em(m.tableSize), sizesSetByHand: sizesSetByHand,
        cellPadding: (CGFloat(m.cellPadding[0]), CGFloat(m.cellPadding[1])), radius: CGFloat(m.tableRadius),
        narrowestTable: CGFloat(m.tableMinWidth), caption: caption))
  }
}
