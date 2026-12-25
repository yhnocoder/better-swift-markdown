import CodeUI
import CoreGraphics
import CoreText
import Foundation
import MarkdownCore
import TypesetCore

/// A band across a column that is never divided: a line of text or of code, a table's row, a picture, a formula
struct Row {
  enum Content {
    /// one line of a text whose lines are rows of their own, its place counted from the row's top
    case line(TextBlock, TextBlock.Line)
    /// anything else, its place counted from the row's top
    case item(Item)
  }
  /// the space over it that its own block has: a gap between nested blocks, a panel's padding
  var above: CGFloat = 0
  var height: CGFloat = 0
  /// the space under it, a panel's padding
  var below: CGFloat = 0
  var content: [Content] = []
}

/// What is drawn around some rows rather than in one of them, made again from the rows that are really placed
struct Cover {
  enum Kind {
    /// a list item's marker, its place counted from the item's top
    case item(Item)
    case quote(x: CGFloat, width: CGFloat)
    /// a code block's panel; `scrolls`: where the body of one that does not wrap starts in the source
    case panel(x: CGFloat, width: CGFloat, radius: CGFloat, padding: CGFloat, scrolls: Int?)
    case frame(x: CGFloat, width: CGFloat, radius: CGFloat)
    /// a table's border and the lines between its columns (`dividers`, from its left) and rows; `room`: how wide it may
    /// draw
    case table(x: CGFloat, width: CGFloat, dividers: [CGFloat], radius: CGFloat, room: CGFloat)
  }
  var kind: Kind
  var rows: Range<Int>
  /// how far over its first row it starts and under its last row it ends
  var lead: CGFloat
  var trail: CGFloat
}

/// A block's rows, set in one width
struct BlockRows {
  private(set) var rows: [Row] = []
  /// an outer one before those in it
  private(set) var covers: [Cover] = []
  /// how far right its widest paragraph line, code line or table reaches
  private(set) var widest: CGFloat = 0

  init(_ block: PreparedBlock, width: CGFloat) {
    add(block, x: 0, width: width)
  }

  /// every block has a row, an empty one if need be, for the gaps around it to stand by
  private mutating func add(_ b: PreparedBlock, x: CGFloat, width: CGFloat) {
    let first = rows.count
    switch b.content {
    case .text(let t):
      add(t, x: x, width: width)
    case .quote(let children, let bar, let padding):
      cover(.quote(x: x, width: bar)) {
        $0.add(children, x: x + padding + bar, width: width - (padding + bar))
      }
    case .list(let list):
      add(list, x: x, width: width)
    case .code(let code):
      add(code, x: x, width: width)
    case .openDiagram(let code, let diagram, let gap):
      add(code, x: x, width: width)
      if let diagram {
        add(diagram, x: x, width: width)
        rows[rows.count - 1].above += gap
      } else {
        rows[rows.count - 1].below += gap
      }
    case .diagram(let d):
      add(d, x: x, width: width)
    case .math(let math):
      add(math, x: x, width: width)
    case .openMath(let tex, let math, let padding):
      cover(.frame(x: x, width: width, radius: 6)) {
        let first = $0.rows.count
        $0.add(tex, x: x + padding, width: width - 2 * padding)
        $0.rows[first].above += padding
        $0.add(math, x: x, width: width)
      }
    case .table(let t):
      add(t, x: x, width: width)
    case .rule:
      rows.append(
        Row(
          height: 1,
          content: [.item(.fill(CGRect(x: x, y: 0, width: width, height: 1), radius: 0, Ink(.hair)))]))
    case .nothing:
      break
    }
    if rows.count == first { rows.append(Row()) }
  }

  private mutating func add(_ stack: PreparedStack, x: CGFloat, width: CGFloat) {
    for (gap, b) in stack.blocks {
      let first = rows.count
      add(b, x: x, width: width)
      rows[first].above += gap
    }
  }

  /// `body` adds the rows that `kind` is drawn around
  private mutating func cover(_ kind: Cover.Kind, _ body: (inout BlockRows) -> Void) {
    let at = covers.count
    let first = rows.count
    covers.append(Cover(kind: kind, rows: first..<first, lead: 0, trail: 0))
    body(&self)
    if rows.count == first { rows.append(Row()) }
    covers[at].rows = first..<rows.count
    covers[at].lead = rows[first].above
    covers[at].trail = rows[rows.count - 1].below
  }

  // MARK: text

  private mutating func add(_ t: PreparedText, x: CGFloat, width: CGFloat) {
    let block = Self.set(t, x: x, width: width)
    if t.caret { widest = max(widest, x + block.widest) }
    add(linesOf: block)
  }

  private mutating func add(linesOf block: TextBlock) {
    for l in block.lines {
      let line = l.moved(by: -l.top)
      rows.append(Row(height: l.height, content: [.line(block, line)] + Self.atoms(line).map { .item($0) }))
    }
  }

  /// Where the first line-break opportunity after `start` is (the end of the word there, with its spaces)
  private static func nextBreak(_ s: NSString, from start: Int, _ n: Int) -> Int {
    let t = CFStringTokenizerCreate(
      nil, s, CFRange(location: start, length: n - start), kCFStringTokenizerUnitLineBreak, nil)
    guard CFStringTokenizerAdvanceToNextToken(t) != [] else { return n }
    let r = CFStringTokenizerGetCurrentTokenRange(t)
    return r.location + r.length
  }

  /// CSS line boxes, the first at 0: every line is `lineHeight` × the font size tall, its baseline where half-leading
  /// puts the strut font's ascent; an atom taller than that makes its line taller.
  /// `room`: the width its images are sized by, when not `width`; `breaks`: the caller's own lines (code's, cut where
  /// its characters reach the width)
  private static func set(
    _ t: PreparedText, x: CGFloat, width: CGFloat, room: CGFloat? = nil, wrap: Bool = true, breaks: [Int]? = nil
  ) -> TextBlock {
    let d = t.display.laid(in: room ?? width)
    let style = t.style
    let strut = FontBook.font(style.families, size: style.size, weight: style.weight, italic: style.italic)
    let lh = t.lineHeight * style.size
    let strutAbove = FontBook.baseline(strut, lineHeight: lh)
    var lines: [TextBlock.Line] = []
    var top: CGFloat = 0
    let attr = d.string
    let n = attr.length
    var widest: CGFloat = 0
    if n == 0 {
      // an empty paragraph keeps one line's height
      let line = CTLineCreateWithAttributedString(NSAttributedString(string: ""))
      lines.append(.init(line: line, origin: CGPoint(x: x, y: strutAbove), top: 0, height: lh, range: NSRange()))
      let block = TextBlock(display: d, lines: lines, frame: CGRect(x: x, y: 0, width: width, height: lh))
      block.caret = t.caret
      return block
    }
    let ts = CTTypesetterCreateWithAttributedString(attr)
    var start = 0
    while start < n {
      var len = wrap ? CTTypesetterSuggestLineBreak(ts, start, Double(width)) : n - start
      if let breaks {
        len = lines.count < breaks.count ? breaks[lines.count] : n - start
      } else if !wrap {
        let nl = (attr.string as NSString).rangeOfCharacter(
          from: .newlines, range: NSRange(location: start, length: n - start)
        ).location
        if nl != NSNotFound { len = nl - start + 1 }
      }
      // min-content (a Text as narrow as it goes, laid out 1 wide): lines break only where a line may break, a word
      // whole, as CSS measures it; the typesetter would break inside a word that does not fit
      if wrap, width <= 1 { len = max(len, nextBreak(attr.string as NSString, from: start, n) - start) }
      len = max(1, len)
      let line = CTTypesetterCreateLine(ts, CFRange(location: start, length: len))
      var above = strutAbove
      var below = lh - strutAbove
      var align = t.align
      for run in CTLineGetGlyphRuns(line) as! [CTRun] {
        guard let a = (CTRunGetAttributes(run) as NSDictionary)[Attr.atom] as? AtomBox else { continue }
        above = max(above, a.ascent)
        below = max(below, a.descent)
        if a.center { align = .center }
      }
      let lw = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line))
      widest = max(widest, lw)
      let lx =
        switch align {
        case .left: x
        case .center: x + max(0, (width - lw) / 2)
        case .right: x + max(0, width - lw)
        }
      lines.append(
        .init(
          line: line, origin: CGPoint(x: lx, y: top + above), top: top, height: above + below,
          range: NSRange(location: start, length: len)))
      top += above + below
      start += len
    }
    let block = TextBlock(
      display: d, lines: lines, frame: CGRect(x: x, y: 0, width: wrap ? width : widest, height: top), widest: widest)
    block.caret = t.caret
    return block
  }

  /// images and formulas of a line, placed where their characters are
  private static func atoms(_ l: TextBlock.Line) -> [Item] {
    var out: [Item] = []
    for run in CTLineGetGlyphRuns(l.line) as! [CTRun] {
      let attrs = CTRunGetAttributes(run) as NSDictionary
      guard let a = attrs[Attr.atom] as? AtomBox else { continue }
      let x = l.origin.x + CTLineGetOffsetForStringIndex(l.line, CTRunGetStringRange(run).location, nil)
      switch a.content {
      case .math(let pic, let size):
        let color = attrs[Attr.ink] as? Ink ?? Ink(.ink)
        out.append(.math(pic, size: size, origin: CGPoint(x: x, y: l.origin.y), color: color))
      case .image(let src, let nth, let figure, let broken, let frame, let loops):
        // the box is centred on the baseline less half an x-height (vertical-align: middle)
        let mid = (a.ascent - a.descent) / 2
        let top = l.origin.y - mid - figure.height / 2
        if figure.broken == nil {
          let r = CGRect(x: x, y: top, width: figure.image.width, height: figure.image.height)
          out.append(
            .image(
              MarkdownImageSlot(src: src, nth: nth, frame: r, stillFrame: frame, loops: loops, broken: broken)))
        }
        if figure.broken != nil || figure.caption != nil {
          out.append(.figure(figure, CGRect(x: x, y: top, width: figure.width, height: figure.height)))
        }
      case .annot(let box):
        out.append(.annot(box, CGPoint(x: x, y: l.origin.y - box.baseline)))
      case .ref(let box):
        out.append(.ref(box, CGPoint(x: x, y: l.origin.y)))
      case .spacer:
        break
      }
    }
    return out
  }

  // MARK: lists

  private mutating func add(_ list: PreparedList, x: CGFloat, width: CGFloat) {
    for item in list.items {
      let first = rows.count
      let cx = x + item.inset
      cover(.item(Self.marker(item.marker, at: cx))) {
        $0.add(item.children, x: cx, width: width - item.inset)
        if $0.rows.count == first { $0.rows.append(Row()) }
        let height = $0.rows[first...].reduce(0) { $0 + $1.above + $1.height + $1.below }
        $0.rows[$0.rows.count - 1].below += max(0, item.least - height)
      }
      rows[first].above += item.gap
    }
  }

  private static func marker(_ m: PreparedList.Marker, at cx: CGFloat) -> Item {
    switch m {
    case .checkbox(let r, let checked, let radius):
      return .checkbox(r.offsetBy(dx: cx, dy: 0), checked: checked, radius: radius)
    case .bullet(let r, let kind):
      return .bullet(r.offsetBy(dx: cx, dy: 0), kind, Ink(.ink3))
    case .number(let t):
      let b = set(t, x: 0, width: 1000, wrap: false)
      let w = b.lines.first.map { CGFloat(CTLineGetTypographicBounds($0.line, nil, nil, nil)) } ?? 0
      let lines = b.lines.map {
        TextBlock.Line(
          line: $0.line, origin: CGPoint(x: cx - w, y: $0.origin.y), top: $0.top, height: $0.height, range: $0.range)
      }
      return .text(
        TextBlock(
          display: b.display, lines: lines, frame: CGRect(x: cx - w, y: 0, width: w, height: b.frame.height)))
    }
  }

  // MARK: code

  private mutating func add(_ code: PreparedCode, x: CGFloat, width: CGFloat) {
    let (pv, ph) = code.padding
    let kind = Cover.Kind.panel(
      x: x, width: width, radius: code.radius, padding: ph, scrolls: code.wraps ? nil : code.start)
    cover(kind) {
      let first = $0.rows.count
      for line in code.lines {
        // lines in UTF-16 units of what is shown, from CodeLines' cuts of its characters
        var breaks: [Int]?
        if code.wraps {
          var units = line.units[...]
          breaks = CodeLines.cuts(line.advances, width: width - 2 * ph).map { n in
            defer { units = units.dropFirst(n) }
            return units.prefix(n).reduce(0, +)
          }
        }
        let block = Self.set(line.text, x: x + ph, width: width - 2 * ph, wrap: code.wraps, breaks: breaks)
        $0.widest = max($0.widest, x + 2 * ph + block.widest)
        $0.add(linesOf: block)
      }
      $0.rows[first].above += pv
      $0.rows[$0.rows.count - 1].below += pv
    }
  }

  // MARK: diagrams and formulas

  private mutating func add(_ d: PreparedDiagram, x: CGFloat, width: CGFloat) {
    guard case .ok(let w, let h, let paths, let texts) = d.result(in: width) else { return }
    // centred in the body (.mmd.ok: flex, justify-content: center)
    let frame = CGRect(x: x + max(0, (width - CGFloat(w)) / 2), y: 0, width: CGFloat(w), height: CGFloat(h))
    rows.append(
      Row(
        height: frame.height,
        content: [
          .item(
            .clip(CGRect(x: x, y: 0, width: width, height: frame.height), [.diagram(paths, texts, frame)]))
        ]))
  }

  private mutating func add(_ math: PreparedMath, x: CGFloat, width: CGFloat) {
    switch math {
    case .formula(let pic, let tag, let size, let color, let baseline, let height):
      // centred; a tag at the right edge on the formula's baseline, as KaTeX places it
      let w = CGFloat(pic.width) * size
      var row = Row(
        height: height,
        content: [
          .item(
            .math(
              pic, size: size, origin: CGPoint(x: x + max(0, (width - w) / 2), y: baseline), color: color))
        ])
      if let tag {
        row.content.append(
          .item(
            .math(
              tag, size: size, origin: CGPoint(x: x + width - CGFloat(tag.width) * size, y: baseline),
              color: color)))
      }
      rows.append(row)
    case .source(let t, let padding):
      let first = rows.count
      add(t, x: x, width: width)
      rows[first].above += padding
      rows[rows.count - 1].below += padding
    }
  }

  // MARK: tables

  private mutating func add(_ t: PreparedTable, x: CGFloat, width: CGFloat) {
    let (pv, ph) = t.padding
    let spacing = 2 * ph + 1
    let (natural, least) = t.measured(in: width)
    let columns = TableColumns(
      natural: natural.map { Double($0) }, least: least.map { Double($0) }, minimum: Double(t.minimum),
      spacing: Double(spacing), available: Double(width), given: (t.given?.cols ?? []).map { $0.map { Double($0) } },
      leastGiven: 25, leastTotal: Double(min(t.leastTotal, width)))
    let widths = columns.widths.map { CGFloat($0) }
    let total = CGFloat(columns.total)
    widest = max(widest, x + total)
    var dividers: [CGFloat] = []
    var right: CGFloat = 1
    for w in widths.dropLast() {
      right += w + spacing
      dividers.append(right - 1)
    }
    let kind = Cover.Kind.table(
      x: x, width: total, dividers: dividers, radius: t.radius, room: max(width, total))
    cover(kind) {
      for (r, cells) in t.cells.enumerated() {
        var cx = x + 1
        var height: CGFloat = 0
        var texts: [TextBlock] = []
        for (c, cell) in cells.enumerated() {
          let block = Self.set(cell, x: cx + ph, width: widths[c], room: width).moved(by: pv)
          texts.append(block)
          height = max(height, block.frame.height + 2 * pv)
          cx += widths[c] + spacing
        }
        if let h = t.given?.rows?[safe: r] ?? nil { height = max(height, CGFloat(h)) }
        var items = texts.map { Item.text($0) } + texts.flatMap { $0.lines.flatMap(Self.atoms) }
        if r == 0 {
          items.insert(
            .header(CGRect(x: x + 1, y: 0, width: total - 2, height: height), radius: t.radius - 1, Ink(.fill)), at: 0)
        }
        // the border or the line between two rows is over each row, the border under the last
        $0.rows.append(
          Row(above: 1, height: height, below: r == t.cells.count - 1 ? 1 : 0, content: items.map { .item($0) }))
      }
    }
    if let (gap, text, after) = t.caption {
      let first = rows.count
      add(text, x: x, width: width)
      rows[first].above += gap
      rows[rows.count - 1].below += after
    }
  }
}

/// Rows put one under another, with what is drawn around them
struct PlacedRows {
  private(set) var items: [Item] = []
  private(set) var images: [MarkdownImageSlot] = []
  /// under the last row
  private(set) var bottom: CGFloat

  private struct Open {
    let cover: Cover
    let top: CGFloat
    /// what was drawn before it
    let before: [Item]
  }
  private var open: [Open] = []
  /// the text whose lines are being placed, and where it stands in `items`
  private var text: (source: TextBlock, at: Int, lines: [TextBlock.Line])?

  init(_ block: BlockRows, at top: CGFloat) {
    bottom = top
    var next = 0
    for (i, row) in block.rows.enumerated() {
      let y = bottom + row.above
      while next < block.covers.count, block.covers[next].rows.lowerBound == i {
        begin(block.covers[next], at: y - block.covers[next].lead)
        next += 1
      }
      if let o = open.last, i > o.cover.rows.lowerBound, case .table(let x, let width, _, _, _) = o.cover.kind {
        items.append(.fill(CGRect(x: x + 1, y: bottom, width: width - 2, height: 1), radius: 0, Ink(.hair)))
      }
      for c in row.content { place(c, at: y) }
      while let o = open.last, o.cover.rows.upperBound == i + 1 {
        end(o, at: y + row.height + o.cover.trail)
      }
      bottom = y + row.height + row.below
    }
    endText()
  }

  private mutating func place(_ c: Row.Content, at y: CGFloat) {
    switch c {
    case .item(let item):
      let item = item.moved(by: y)
      if case .image(let slot) = item { images.append(slot) }
      items.append(item)
    case .line(let source, let line):
      if text?.source !== source {
        endText()
        text = (source, items.count, [])
        items.append(.text(source))
      }
      text?.lines.append(line.moved(by: y))
    }
  }

  /// a text's lines, placed one by one, are one text again for the caret and for drawing
  private mutating func endText() {
    guard let t = text, let first = t.lines.first, let last = t.lines.last else { return }
    let f = t.source.frame
    let block = TextBlock(
      display: t.source.display, lines: t.lines,
      frame: CGRect(x: f.minX, y: first.top, width: f.width, height: last.top + last.height - first.top),
      widest: t.source.widest)
    block.caret = t.source.caret
    items[t.at] = .text(block)
    text = nil
  }

  private mutating func begin(_ cover: Cover, at top: CGFloat) {
    endText()
    open.append(Open(cover: cover, top: top, before: items))
    items = []
    if case .item(let marker) = cover.kind { items.append(marker.moved(by: top)) }
  }

  private mutating func end(_ o: Open, at bottom: CGFloat) {
    endText()
    open.removeLast()
    let inner = items
    let top = o.top
    items = o.before
    switch o.cover.kind {
    case .item:
      items += inner
    case .quote(let x, let width):
      items += inner
      items.append(.fill(CGRect(x: x, y: top, width: width, height: bottom - top), radius: 0, Ink(.hair)))
    case .frame(let x, let width, let radius):
      items += inner
      items.append(
        .stroke(CGRect(x: x, y: top, width: width, height: bottom - top), radius: radius, Ink(.hair), width: 1))
    case .panel(let x, let width, let radius, let padding, let scrolls):
      let box = CGRect(x: x, y: top, width: width, height: bottom - top)
      if let start = scrolls {
        // Chrome counts the end padding into a scroller's width, so the longest line can scroll clear of the edge
        var right = x
        for case .text(let t) in inner { right = max(right, t.frame.minX + t.widest + padding) }
        let s = CodeScroller(box: box, room: max(0, right - box.maxX), start: start)
        for case .text(let t) in inner { t.scroller = s }
      }
      items.append(.fill(box, radius: radius, Ink(.codeBlock)))
      // a long line is cut at the block's edge (overflow: hidden on the padding box)
      items.append(.clip(box, inner))
    case .table(let x, let width, let dividers, let radius, let room):
      let frame = CGRect(x: x, y: top, width: width, height: bottom - top)
      let lines = dividers.map {
        Item.fill(CGRect(x: x + $0, y: top + 1, width: 1, height: frame.height - 2), radius: 0, Ink(.hair))
      }
      let border = Item.stroke(frame.insetBy(dx: 0.5, dy: 0.5), radius: radius - 0.5, Ink(.hair), width: 1)
      // all of it, past the Note's width too: the Note's edges cut it where it is scrolled to (BlockLayout.draw)
      items.append(
        .clip(CGRect(x: x, y: top - 1, width: room, height: frame.height + 2), inner + lines + [border]))
    }
  }
}

extension TextBlock.Line {
  func moved(by dy: CGFloat) -> TextBlock.Line {
    .init(line: line, origin: CGPoint(x: origin.x, y: origin.y + dy), top: top + dy, height: height, range: range)
  }
}

extension TextBlock {
  func moved(by dy: CGFloat) -> TextBlock {
    let t = TextBlock(
      display: display, lines: lines.map { $0.moved(by: dy) }, frame: frame.offsetBy(dx: 0, dy: dy), widest: widest)
    t.caret = caret
    return t
  }
}

extension Item {
  func moved(by dy: CGFloat) -> Item {
    func m(_ r: CGRect) -> CGRect { r.offsetBy(dx: 0, dy: dy) }
    func m(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: p.y + dy) }
    if dy == 0 { return self }
    switch self {
    case .text(let t): return .text(t.moved(by: dy))
    case .fill(let r, let radius, let c): return .fill(m(r), radius: radius, c)
    case .stroke(let r, let radius, let c, let w): return .stroke(m(r), radius: radius, c, width: w)
    case .line(let a, let b, let c, let w): return .line(m(a), m(b), c, width: w)
    case .checkbox(let r, let checked, let radius): return .checkbox(m(r), checked: checked, radius: radius)
    case .header(let r, let radius, let c): return .header(m(r), radius: radius, c)
    case .clip(let r, let inner): return .clip(m(r), inner.map { $0.moved(by: dy) })
    case .image(let s): return .image(s.moved(by: dy))
    case .diagram(let paths, let texts, let r): return .diagram(paths, texts, m(r))
    case .figure(let f, let r): return .figure(f, m(r))
    case .annot(let b, let o): return .annot(b, m(o))
    case .ref(let b, let o): return .ref(b, m(o))
    case .bullet(let r, let kind, let c): return .bullet(m(r), kind, c)
    case .math(let p, let size, let o, let c): return .math(p, size: size, origin: m(o), color: c)
    }
  }
}
