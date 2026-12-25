import CodeUI
import CoreGraphics
import CoreText
import Foundation
import MarkdownCore
import TypesetCore

enum RowWidth {
  case limited(CGFloat)
  case natural(filling: CGFloat?)

  var lineLimit: CGFloat? {
    if case .limited(let width) = self { width } else { nil }
  }

  var outer: CGFloat? {
    switch self {
    case .limited(let width): width
    case .natural(let outer): outer
    }
  }

  var extent: CGFloat { outer ?? 0 }

  func inset(by inset: CGFloat) -> RowWidth {
    switch self {
    case .limited(let width): .limited(width - inset)
    case .natural(let outer): .natural(filling: outer.map { max(0, $0 - inset) })
    }
  }
}

enum LineBreaks {
  case fitting
  case newlinesOnly
  case given([Int])
}

struct Row {
  enum Content {
    case line(TextBlock, TextBlock.Line)
    case item(Item)
  }
  var above: CGFloat = 0
  var height: CGFloat = 0
  var below: CGFloat = 0
  var content: [Content] = []
}

struct Cover {
  enum Kind {
    case listMarker(Item)
    case quote(x: CGFloat, width: CGFloat)
    case panel(x: CGFloat, width: CGFloat, radius: CGFloat, padding: CGFloat, scrollerBodyStart: Int?)
    case frame(x: CGFloat, width: CGFloat, radius: CGFloat)
    case table(x: CGFloat, width: CGFloat, columnLines: [CGFloat], radius: CGFloat, drawableWidth: CGFloat)
  }
  static let tableLine: CGFloat = 1
  private static let openMathCornerRadius: CGFloat = 6

  static func openMathFrame(x: CGFloat, width: CGFloat) -> Kind {
    .frame(x: x, width: width, radius: openMathCornerRadius)
  }

  var kind: Kind
  var rows: Range<Int>
  var insetAbove: CGFloat
  var insetBelow: CGFloat
}

struct BlockRows {
  private(set) var rows: [Row] = []
  private(set) var covers: [Cover] = []
  private(set) var widest: CGFloat = 0

  private let overflow: Overflow

  init(_ block: PreparedBlock, width: RowWidth, overflow: Overflow = .allow) {
    self.overflow = overflow
    add(block, x: 0, width: width)
  }

  private mutating func add(_ b: PreparedBlock, x: CGFloat, width: RowWidth) {
    let first = rows.count
    switch b.content {
    case .text(let t):
      add(t, x: x, width: width)
    case .quote(let children, let bar, let padding):
      cover(.quote(x: x, width: bar)) {
        $0.add(children, x: x + padding + bar, width: width.inset(by: padding + bar))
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
      cover(Cover.openMathFrame(x: x, width: width.extent)) {
        let first = $0.rows.count
        $0.add(tex, x: x + padding, width: width.inset(by: 2 * padding))
        $0.rows[first].above += padding
        $0.add(math, x: x, width: width)
      }
    case .table(let t):
      add(t, x: x, width: width)
    case .rule:
      rows.append(
        Row(
          height: 1,
          content: [.item(.fill(CGRect(x: x, y: 0, width: width.extent, height: 1), radius: 0, Ink(.hair)))]))
    case .nothing:
      break
    }
    ensureRow(since: first)
  }

  private mutating func ensureRow(since first: Int) {
    if rows.count == first { rows.append(Row()) }
  }

  private mutating func add(_ stack: PreparedStack, x: CGFloat, width: RowWidth) {
    for (gapBefore, b) in stack.blocks {
      let first = rows.count
      add(b, x: x, width: width)
      rows[first].above += gapBefore
    }
  }

  private mutating func cover(_ kind: Cover.Kind, _ body: (inout BlockRows) -> Void) {
    let at = covers.count
    let first = rows.count
    covers.append(Cover(kind: kind, rows: first..<first, insetAbove: 0, insetBelow: 0))
    body(&self)
    ensureRow(since: first)
    covers[at].rows = first..<rows.count
    covers[at].insetAbove = rows[first].above
    covers[at].insetBelow = rows[rows.count - 1].below
  }

  private mutating func add(_ t: PreparedText, x: CGFloat, width: RowWidth) {
    let block = Self.set(t, x: x, width: width, overflow: overflow)
    if t.holdsCaret { widest = max(widest, x + block.widest) }
    add(linesOf: block)
  }

  private mutating func add(linesOf block: TextBlock) {
    for l in block.lines {
      let line = l.moved(by: -l.top)
      rows.append(Row(height: l.height, content: [.line(block, line)] + Self.atoms(line).map { .item($0) }))
    }
  }

  private static func wordEnd(_ s: NSString, from start: Int, _ n: Int) -> Int {
    let t = CFStringTokenizerCreate(
      nil, s, CFRange(location: start, length: n - start), kCFStringTokenizerUnitLineBreak, nil)
    guard CFStringTokenizerAdvanceToNextToken(t) != [] else { return n }
    let r = CFStringTokenizerGetCurrentTokenRange(t)
    return r.location + r.length
  }

  private static func set(
    _ t: PreparedText, x: CGFloat, width: RowWidth, breaks: LineBreaks = .fitting, overflow: Overflow = .allow
  ) -> TextBlock {
    var d = t.display.laid(in: width.outer)
    if overflow == .fit, let limit = width.lineLimit { d = d.fittingDisplayFormulas(in: limit) }
    let extent = width.extent
    let limit = t.display.dependsOnWidth ? width.outer : width.lineLimit
    let style = t.style
    let strut = FontBook.font(style.families, size: style.size, weight: style.weight, italic: style.italic)
    let lh = t.lineHeightRatio * style.size
    let strutAbove = FontBook.baseline(strut, lineHeight: lh)
    var lines: [TextBlock.Line] = []
    var top: CGFloat = 0
    let attr = d.string
    let n = attr.length
    var widest: CGFloat = 0
    if n == 0 {
      let line = PaintedLine("", font: nil, ink: style.color)
      lines.append(.init(painted: line, origin: CGPoint(x: x, y: strutAbove), top: 0, height: lh, range: NSRange()))
      let block = TextBlock(display: d, lines: lines, frame: CGRect(x: x, y: 0, width: extent, height: lh))
      block.caret = t.holdsCaret
      return block
    }
    let ts = CTTypesetterCreateWithAttributedString(attr)
    func lengthToNewline(from start: Int) -> Int {
      let newline = (attr.string as NSString).rangeOfCharacter(
        from: .newlines, range: NSRange(location: start, length: n - start)
      ).location
      return newline == NSNotFound ? n - start : newline - start + 1
    }
    func length(from start: Int) -> Int {
      switch breaks {
      case .newlinesOnly: return lengthToNewline(from: start)
      case .given(let lengths): return lines.count < lengths.count ? lengths[lines.count] : n - start
      case .fitting:
        return limit.map { CTTypesetterSuggestLineBreak(ts, start, Double($0)) } ?? lengthToNewline(from: start)
      }
    }
    func lengthKeepingWords(from start: Int) -> Int {
      if case .newlinesOnly = breaks { return length(from: start) }
      guard let limit, limit <= 1 else { return length(from: start) }
      return max(length(from: start), wordEnd(attr.string as NSString, from: start, n) - start)
    }
    var start = 0
    while start < n {
      let len = max(1, lengthKeepingWords(from: start))
      let line = CTTypesetterCreateLine(ts, CFRange(location: start, length: len))
      let painted = PaintedLine(line)
      var above = strutAbove
      var below = lh - strutAbove
      var align = t.align
      for a in painted.atoms {
        above = max(above, a.box.ascent)
        below = max(below, a.box.descent)
        if a.box.center { align = .center }
      }
      let lw = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line))
      widest = max(widest, lw)
      let lx =
        switch align {
        case .left: x
        case .center: x + max(0, (extent - lw) / 2)
        case .right: x + max(0, extent - lw)
        }
      lines.append(
        .init(
          painted: painted, origin: CGPoint(x: lx, y: top + above), top: top, height: above + below,
          range: NSRange(location: start, length: len)))
      top += above + below
      start += len
    }
    let frameWidth = if case .newlinesOnly = breaks { widest } else { extent }
    let block = TextBlock(
      display: d, lines: lines, frame: CGRect(x: x, y: 0, width: frameWidth, height: top), widest: widest)
    block.caret = t.holdsCaret
    return block
  }

  private static func atoms(_ l: TextBlock.Line) -> [Item] {
    var out: [Item] = []
    for a in l.painted.atoms {
      let x = l.origin.x + a.x
      switch a.box.content {
      case .math(let pic, let size):
        out.append(.math(pic, size: size, origin: CGPoint(x: x, y: l.origin.y), color: a.ink))
      case .image(let src, let nth, let figure, let broken, let frame, let loops):
        let mid = (a.box.ascent - a.box.descent) / 2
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

  private mutating func add(_ list: PreparedList, x: CGFloat, width: RowWidth) {
    for item in list.items {
      let first = rows.count
      let cx = x + item.textInset
      cover(.listMarker(Self.marker(item.marker, at: cx))) {
        $0.add(item.children, x: cx, width: width.inset(by: item.textInset))
        $0.ensureRow(since: first)
        let height = $0.rows[first...].reduce(0) { $0 + $1.above + $1.height + $1.below }
        $0.rows[$0.rows.count - 1].below += max(0, item.minimumHeight - height)
      }
      rows[first].above += item.gapBefore
    }
  }

  private static func marker(_ m: PreparedList.Marker, at cx: CGFloat) -> Item {
    switch m {
    case .checkbox(let r, let checked, let radius):
      return .checkbox(r.offsetBy(dx: cx, dy: 0), checked: checked, radius: radius)
    case .bullet(let r, let kind):
      return .bullet(r.offsetBy(dx: cx, dy: 0), kind, Ink(.ink3))
    case .number(let t):
      let b = set(t, x: 0, width: .natural(filling: nil), breaks: .newlinesOnly)
      let w = b.lines.first?.painted.width ?? 0
      let lines = b.lines.map {
        TextBlock.Line(
          painted: $0.painted, origin: CGPoint(x: cx - w, y: $0.origin.y), top: $0.top, height: $0.height,
          range: $0.range)
      }
      return .text(
        TextBlock(
          display: b.display, lines: lines, frame: CGRect(x: cx - w, y: 0, width: w, height: b.frame.height)))
    }
  }

  private mutating func add(_ code: PreparedCode, x: CGFloat, width: RowWidth) {
    let (pv, ph) = code.padding
    let kind = Cover.Kind.panel(
      x: x, width: width.extent, radius: code.radius, padding: ph, scrollerBodyStart: code.wraps ? nil : code.bodyStart)
    cover(kind) {
      let first = $0.rows.count
      for line in code.lines {
        let textWidth = width.inset(by: 2 * ph)
        var breaks = LineBreaks.newlinesOnly
        if code.wraps {
          var units = line.characterUTF16Lengths[...]
          breaks = .given(
            CodeLines.cuts(line.characterAdvances, width: textWidth.lineLimit ?? .infinity).map { n in
              defer { units = units.dropFirst(n) }
              return units.prefix(n).reduce(0, +)
            })
        }
        let block = Self.set(line.text, x: x + ph, width: textWidth, breaks: breaks)
        $0.widest = max($0.widest, x + 2 * ph + block.widest)
        $0.add(linesOf: block)
      }
      $0.rows[first].above += pv
      $0.rows[$0.rows.count - 1].below += pv
    }
  }

  private mutating func add(_ d: PreparedDiagram, x: CGFloat, width: RowWidth) {
    guard case .ok(let w, let h, let paths, let texts) = d.result(in: width.outer) else { return }
    let frame = CGRect(x: x + max(0, (width.extent - CGFloat(w)) / 2), y: 0, width: CGFloat(w), height: CGFloat(h))
    rows.append(
      Row(
        height: frame.height,
        content: [
          .item(
            .clip(CGRect(x: x, y: 0, width: width.extent, height: frame.height), [.diagram(paths, texts, frame)]))
        ]))
  }

  private mutating func add(_ math: PreparedMath, x: CGFloat, width: RowWidth) {
    switch math {
    case .formula(let sized, let hasLetters, let color, let padding):
      let size = sized.size
      var formula = sized.formula
      var rightEdge = CGFloat.infinity
      if overflow == .fit, let limit = width.lineLimit {
        let ems = Double(limit / size)
        formula = formula.fitted(inEms: ems)
        rightEdge = CGFloat(formula.widthLeftByTag(of: ems)) * size
      }
      let line = KaTeXDisplayLine(formula.picture, size: size, hasLetters: hasLetters)
      let baseline = padding + line.above
      let w = CGFloat(formula.picture.width) * size
      let left = max(0, min((width.extent - w) / 2, rightEdge - w))
      var row = Row(
        height: baseline + line.below + padding,
        content: [
          .item(.math(formula.picture, size: size, origin: CGPoint(x: x + left, y: baseline), color: color))
        ])
      if let tag = formula.tag {
        row.content.append(
          .item(
            .math(
              tag, size: size, origin: CGPoint(x: x + width.extent - CGFloat(tag.width) * size, y: baseline),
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

  private mutating func add(_ t: PreparedTable, x: CGFloat, width: RowWidth) {
    let (pv, ph) = t.cellPadding
    let line = Cover.tableLine
    let spacing = 2 * ph + line
    let (cells, content) = t.laid(in: width.outer)
    let available = t.dependsOnWidth ? width.outer : width.lineLimit
    let columns = TableColumns(
      longestLines: content.longestLines.map { Double($0) }, longestWords: content.longestWords.map { Double($0) },
      narrowestContent: Double(t.narrowestContent), cellSpacing: Double(spacing), border: Double(line),
      availableWidth: Double(available ?? .infinity), widthsSetByHand: t.sizesSetByHand?.cols ?? [],
      narrowestSetByHand: PreparedTable.narrowestColumnSetByHand,
      narrowestTable: Double(min(t.narrowestTable, available ?? .infinity)))
    let widths = columns.widths.map { CGFloat($0) }
    let total = CGFloat(columns.total)
    widest = max(widest, x + total)
    var columnLines: [CGFloat] = []
    var right = line
    for w in widths.dropLast() {
      right += w + spacing
      columnLines.append(right - line)
    }
    let kind = Cover.Kind.table(
      x: x, width: total, columnLines: columnLines, radius: t.radius, drawableWidth: max(width.extent, total))
    cover(kind) {
      let overflow = $0.overflow
      for (r, row) in cells.enumerated() {
        var cx = x + line
        var height: CGFloat = 0
        var texts: [TextBlock] = []
        for (c, cell) in row.enumerated() {
          let block = Self.set(cell, x: cx + ph, width: .limited(widths[c]), overflow: overflow)
            .moved(by: pv)
          texts.append(block)
          height = max(height, block.frame.height + 2 * pv)
          cx += widths[c] + spacing
        }
        if let h = t.sizesSetByHand?.rows?[safe: r] ?? nil { height = max(height, CGFloat(h)) }
        var items = texts.map { Item.text($0) } + texts.flatMap { $0.lines.flatMap(Self.atoms) }
        if r == 0 {
          items.insert(
            .header(
              CGRect(x: x + line, y: 0, width: total - 2 * line, height: height), radius: t.radius - line, Ink(.fill)),
            at: 0)
        }
        $0.rows.append(
          Row(
            above: line, height: height, below: r == cells.count - 1 ? line : 0,
            content: items.map { .item($0) }))
      }
    }
    if let (gapBefore, text, gapAfter) = t.caption {
      let first = rows.count
      add(text, x: x, width: width)
      rows[first].above += gapBefore
      rows[rows.count - 1].below += gapAfter
    }
  }
}

struct PlacedRows {
  private(set) var items: [Item] = []
  private(set) var images: [MarkdownImageSlot] = []
  private(set) var bottom: CGFloat

  private struct Open {
    let cover: Cover
    let top: CGFloat
    let firstItem: Int
  }
  private var open: [Open] = []
  private var text: (source: TextBlock, at: Int, lines: [TextBlock.Line])?

  init(_ block: BlockRows, at top: CGFloat) {
    bottom = top
    var next = 0
    for (i, row) in block.rows.enumerated() {
      let y = bottom + row.above
      while next < block.covers.count, block.covers[next].rows.lowerBound == i {
        begin(block.covers[next], at: y - block.covers[next].insetAbove)
        next += 1
      }
      if let o = open.last, i > o.cover.rows.lowerBound, case .table(let x, let width, _, _, _) = o.cover.kind {
        let line = Cover.tableLine
        items.append(
          .fill(CGRect(x: x + line, y: bottom, width: width - 2 * line, height: line), radius: 0, Ink(.hair)))
      }
      for c in row.content { place(c, at: y) }
      while let o = open.last, o.cover.rows.upperBound == i + 1 {
        end(o, at: y + row.height + o.cover.insetBelow)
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
    open.append(Open(cover: cover, top: top, firstItem: items.count))
    if case .listMarker(let marker) = cover.kind { items.append(marker.moved(by: top)) }
  }

  private mutating func removeItems(from first: Int) -> [Item] {
    let removed = Array(items[first...])
    items.removeSubrange(first...)
    return removed
  }

  private mutating func end(_ o: Open, at bottom: CGFloat) {
    endText()
    open.removeLast()
    let top = o.top
    switch o.cover.kind {
    case .listMarker:
      break
    case .quote(let x, let width):
      items.append(.fill(CGRect(x: x, y: top, width: width, height: bottom - top), radius: 0, Ink(.hair)))
    case .frame(let x, let width, let radius):
      items.append(
        .stroke(CGRect(x: x, y: top, width: width, height: bottom - top), radius: radius, Ink(.hair), width: 1))
    case .panel(let x, let width, let radius, let padding, let scrollerBodyStart):
      let inner = removeItems(from: o.firstItem)
      let box = CGRect(x: x, y: top, width: width, height: bottom - top)
      if let start = scrollerBodyStart {
        var scrolledRight = x
        for case .text(let t) in inner { scrolledRight = max(scrolledRight, t.frame.minX + t.widest + padding) }
        let s = CodeScroller(box: box, room: max(0, scrolledRight - box.maxX), start: start)
        for case .text(let t) in inner { t.scroller = s }
      }
      items.append(.fill(box, radius: radius, Ink(.codeBlock)))
      items.append(.clip(box, inner))
    case .table(let x, let width, let columnLines, let radius, let drawableWidth):
      let inner = removeItems(from: o.firstItem)
      let frame = CGRect(x: x, y: top, width: width, height: bottom - top)
      let line = Cover.tableLine
      let lines = columnLines.map {
        Item.fill(
          CGRect(x: x + $0, y: top + line, width: line, height: frame.height - 2 * line), radius: 0, Ink(.hair))
      }
      let border = Item.stroke(
        frame.insetBy(dx: line / 2, dy: line / 2), radius: radius - line / 2, Ink(.hair), width: line)
      items.append(
        .clip(
          CGRect(x: x, y: top - line, width: drawableWidth, height: frame.height + 2 * line), inner + lines + [border]))
    }
  }
}

extension TextBlock.Line {
  func moved(by dy: CGFloat) -> TextBlock.Line {
    .init(
      painted: painted, origin: CGPoint(x: origin.x, y: origin.y + dy), top: top + dy, height: height, range: range)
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
