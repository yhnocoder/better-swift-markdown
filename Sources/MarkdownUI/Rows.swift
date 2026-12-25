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

struct Row {
  enum Content {
    case line(TextBlock, TextBlock.Line)
    case item(Item)
  }
  var height: CGFloat = 0
  var content: [Content] = []
}

struct SetTable {
  let columnWidths: [CGFloat]
  let columnLines: [CGFloat]
  let total: CGFloat
  let drawableWidth: CGFloat

  init(_ table: PreparedTable, width: RowWidth) {
    let line = BlockLeaves.tableLine
    let spacing = 2 * table.cellPadding.horizontal + line
    let available = width.lineLimit
    let content = table.contentWidths(in: available)
    let columns = TableColumns(
      longestLines: content.longestLines.map { Double($0) }, longestWords: content.longestWords.map { Double($0) },
      narrowestContent: Double(table.narrowestContent), cellSpacing: Double(spacing), border: Double(line),
      availableWidth: Double(available ?? .infinity), widthsSetByHand: table.sizesSetByHand?.cols ?? [],
      narrowestSetByHand: PreparedTable.narrowestColumnSetByHand,
      narrowestTable: Double(min(table.narrowestTable, available ?? .infinity)))
    columnWidths = columns.widths.map { CGFloat($0) }
    total = CGFloat(columns.total)
    drawableWidth = max(width.extent, total)
    var right: CGFloat = 0
    columnLines = columnWidths.dropLast().map {
      right += $0 + spacing
      return right
    }
  }
}

struct LeafRows {
  var rows: [Row] = []
  var widest: CGFloat = 0
}

struct RowSetter {
  let width: RowWidth
  var overflow = Overflow.allow

  func rows(of leaf: Leaf, table: (PreparedTable, SetTable)?) -> LeafRows {
    let x = leaf.insets.left
    let width = width.inset(by: leaf.insets.left + leaf.insets.right)
    switch leaf.content {
    case .text(let text):
      let block = Self.set(text, x: x, width: width, overflow: overflow)
      return LeafRows(rows: Self.rows(of: block), widest: text.holdsCaret ? x + block.widest : 0)
    case .codeLine(let line, let wraps):
      let block = Self.set(
        line.text, x: x, width: width, breaks: wraps ? Self.breaks(line, width.lineLimit) : .newlinesOnly)
      return LeafRows(rows: Self.rows(of: block), widest: x + block.widest + leaf.insets.right)
    case .diagram(let diagram):
      return LeafRows(rows: Self.row(diagram, x: x, width: width).map { [$0] } ?? [Row()])
    case .formula(let formula, let hasLetters, let color, let padding):
      return LeafRows(rows: [row(formula, hasLetters: hasLetters, color: color, padding: padding, x: x, width: width)])
    case .tableRow(_, let row):
      guard let (table, set) = table else { return LeafRows(rows: [Row()]) }
      return LeafRows(rows: [self.row(row, of: table, set, x: x, width: width)], widest: x + set.total)
    case .rule:
      let line = Item.fill(CGRect(x: x, y: 0, width: width.extent, height: 1), radius: 0, Ink(.hair))
      return LeafRows(rows: [Row(height: 1, content: [.item(line)])])
    case .empty:
      return LeafRows(rows: [Row()])
    }
  }

  private static func rows(of block: TextBlock) -> [Row] {
    block.lines.map { l in
      let line = l.moved(by: -l.top)
      return Row(height: l.height, content: [.line(block, line)] + atoms(line).map { .item($0) })
    }
  }

  private static func breaks(_ line: PreparedCode.Line, _ limit: CGFloat?) -> LineBreaks {
    var units = line.characterUTF16Lengths[...]
    return .given(
      CodeLines.cuts(line.characterAdvances, width: limit ?? .infinity).map { n in
        defer { units = units.dropFirst(n) }
        return units.prefix(n).reduce(0, +)
      })
  }

  private static func set(
    _ t: PreparedText, x: CGFloat, width: RowWidth, breaks: LineBreaks = .fitting, overflow: Overflow = .allow
  ) -> TextBlock {
    var d = t.display.laid(in: width.outer)
    if overflow == .fit, let limit = width.lineLimit {
      d = d.fittingDisplayFormulas { limit - t.setting.indent(ofLineWithFormulaAt: $0) }
    }
    let extent = width.extent
    let style = t.style
    let strut = FontBook.font(style.families, size: style.size, weight: style.weight, italic: style.italic)
    let lh = t.lineHeightRatio * style.size
    let strutAbove = FontBook.baseline(strut, lineHeight: lh)
    if d.string.length == 0 {
      let line = PaintedLine("", font: nil, ink: style.color)
      let lines = [
        TextBlock.Line(painted: line, origin: CGPoint(x: x, y: strutAbove), top: 0, height: lh, range: NSRange())
      ]
      let block = TextBlock(display: d, lines: lines, frame: CGRect(x: x, y: 0, width: extent, height: lh))
      block.caret = t.holdsCaret
      return block
    }
    var setting = t.setting
    if width.lineLimit == nil { setting.hangsPunctuation = false }
    let setter = LineSetter(
      string: d.string, setting: setting, fontSize: style.size,
      limit: t.display.dependsOnWidth ? width.outer : width.lineLimit, breaks: breaks)
    var lines: [TextBlock.Line] = []
    var top: CGFloat = 0
    var widest: CGFloat = 0
    var hang: CGFloat = 0
    for line in setter.lines() {
      var above = strutAbove
      var below = lh - strutAbove
      var alignment = line.alignment
      for a in line.painted.atoms {
        above = max(above, a.box.ascent)
        below = max(below, a.box.descent)
        if a.box.center { alignment = .center }
      }
      widest = max(widest, line.indent + line.width)
      let room = max(0, extent - line.indent - line.width)
      let left =
        switch alignment {
        case .left, .justified: x + line.indent
        case .center: x + line.indent + room / 2
        case .right: x + line.indent + room
        }
      hang = max(hang, left + line.width + line.hang - (x + extent))
      lines.append(
        .init(
          painted: line.painted, origin: CGPoint(x: left, y: top + above), top: top, height: above + below,
          range: line.range))
      top += above + below
    }
    let frameWidth = if case .newlinesOnly = breaks { widest } else { extent }
    let block = TextBlock(
      display: d, lines: lines, frame: CGRect(x: x, y: 0, width: frameWidth, height: top), widest: widest,
      hang: setting.hangsPunctuation ? hang : 0)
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

  static func marker(_ m: PreparedList.Marker, at cx: CGFloat) -> Item {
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

  private static func row(_ d: PreparedDiagram, x: CGFloat, width: RowWidth) -> Row? {
    guard case .ok(let w, let h, let paths, let texts) = d.result(in: width.outer) else { return nil }
    let frame = CGRect(x: x + max(0, (width.extent - CGFloat(w)) / 2), y: 0, width: CGFloat(w), height: CGFloat(h))
    let clip = CGRect(x: x, y: 0, width: width.extent, height: frame.height)
    return Row(height: frame.height, content: [.item(.clip(clip, [.diagram(paths, texts, frame)]))])
  }

  private func row(
    _ sized: SizedFormula, hasLetters: Bool, color: Ink, padding: CGFloat, x: CGFloat, width: RowWidth
  ) -> Row {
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
      let origin = CGPoint(x: x + width.extent - CGFloat(tag.width) * size, y: baseline)
      row.content.append(.item(.math(tag, size: size, origin: origin, color: color)))
    }
    return row
  }

  private func row(_ r: Int, of t: PreparedTable, _ set: SetTable, x: CGFloat, width: RowWidth) -> Row {
    let (pv, ph) = t.cellPadding
    let line = BlockLeaves.tableLine
    var cx = x + line
    var height: CGFloat = 0
    var texts: [TextBlock] = []
    for (cell, columnWidth) in zip(t.cells[r], set.columnWidths) {
      let laid = cell.laid(in: min(columnWidth, width.lineLimit ?? .infinity), shareOf: width.outer)
      let block = Self.set(laid, x: cx + ph, width: .limited(columnWidth), overflow: overflow).moved(by: pv)
      texts.append(block)
      height = max(height, block.frame.height + 2 * pv)
      cx += columnWidth + 2 * ph + line
    }
    if let h = t.sizesSetByHand?.rows?[safe: r] ?? nil { height = max(height, CGFloat(h)) }
    var items = texts.map { Item.text($0) } + texts.flatMap { $0.lines.flatMap(Self.atoms) }
    if r == 0 {
      let background = CGRect(x: x + line, y: 0, width: set.total - 2 * line, height: height)
      items.insert(.header(background, radius: t.radius - line, Ink(.fill)), at: 0)
    }
    return Row(height: height, content: items.map { .item($0) })
  }
}

struct BlockRows {
  let block: BlockLeaves
  let width: RowWidth
  let leaves: [LeafRows]
  let tables: [SetTable]
  var widest: CGFloat { leaves.reduce(0) { max($0, $1.widest) } }

  init(_ block: BlockLeaves, width: RowWidth, overflow: Overflow = .allow) {
    let setter = RowSetter(width: width, overflow: overflow)
    var tables: [SetTable] = []
    leaves = block.leaves.map { leaf in
      guard case .tableRow(let index, _) = leaf.content else { return setter.rows(of: leaf, table: nil) }
      if index == tables.count {
        tables.append(
          SetTable(block.tables[index], width: width.inset(by: leaf.insets.left + leaf.insets.right)))
      }
      return setter.rows(of: leaf, table: (block.tables[index], tables[index]))
    }
    self.block = block
    self.width = width
    self.tables = tables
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

  init(_ rows: BlockRows, at top: CGFloat) {
    bottom = top
    let covers = rows.block.covers
    var next = 0
    for (i, leaf) in rows.leaves.enumerated() {
      bottom += rows.block.leaves[i].gapBefore
      if case .tableRow(let table, let row) = rows.block.leaves[i].content, row > 0 {
        endText()
        separate(rows.tables[table], x: rows.block.leaves[i].insets.left)
      }
      while next < covers.count, covers[next].leaves.lowerBound == i {
        begin(covers[next])
        next += 1
      }
      for row in leaf.rows {
        for c in row.content { place(c, at: bottom) }
        bottom += row.height
      }
      while let last = open.last, last.cover.leaves.upperBound == i + 1 { end(last, rows) }
    }
    endText()
  }

  private mutating func separate(_ table: SetTable, x: CGFloat) {
    let line = BlockLeaves.tableLine
    let separator = CGRect(x: x + line, y: bottom - line, width: table.total - 2 * line, height: line)
    items.append(.fill(separator, radius: 0, Ink(.hair)))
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
      widest: t.source.widest, hang: t.source.hang)
    block.caret = t.source.caret
    items[t.at] = .text(block)
    text = nil
  }

  private mutating func begin(_ cover: Cover) {
    endText()
    open.append(Open(cover: cover, top: bottom, firstItem: items.count))
    if case .listItem(let marker, _) = cover.kind {
      items.append(RowSetter.marker(marker, at: cover.x).moved(by: bottom))
    }
    bottom += cover.padding.top
  }

  private mutating func removeItems(from first: Int) -> [Item] {
    let removed = Array(items[first...])
    items.removeSubrange(first...)
    return removed
  }

  private mutating func end(_ o: Open, _ rows: BlockRows) {
    endText()
    open.removeLast()
    bottom += o.cover.padding.bottom
    let x = o.cover.x
    let frame = CGRect(x: x, y: o.top, width: rows.width.inset(by: x).extent, height: bottom - o.top)
    switch o.cover.kind {
    case .space:
      break
    case .listItem(_, let minimumHeight):
      bottom = max(bottom, o.top + minimumHeight)
    case .quote(let barWidth):
      items.append(.fill(CGRect(x: x, y: o.top, width: barWidth, height: frame.height), radius: 0, Ink(.hair)))
    case .frame(let radius):
      items.append(.stroke(frame, radius: radius, Ink(.hair), width: 1))
    case .panel(let radius, let textPadding, let scrollerBodyStart):
      let inner = removeItems(from: o.firstItem)
      if let start = scrollerBodyStart {
        var scrolledRight = x
        for case .text(let t) in inner { scrolledRight = max(scrolledRight, t.frame.minX + t.widest + textPadding) }
        let s = CodeScroller(box: frame, room: max(0, scrolledRight - frame.maxX), start: start)
        for case .text(let t) in inner { t.scroller = s }
      }
      items.append(.fill(frame, radius: radius, Ink(.codeBlock)))
      items.append(.clip(frame, inner))
    case .table(let index):
      let table = rows.tables[index]
      let radius = rows.block.tables[index].radius
      let line = BlockLeaves.tableLine
      let inner = removeItems(from: o.firstItem)
      let border = CGRect(x: x, y: o.top, width: table.total, height: frame.height)
      let lines = table.columnLines.map {
        Item.fill(
          CGRect(x: x + $0, y: o.top + line, width: line, height: frame.height - 2 * line), radius: 0, Ink(.hair))
      }
      let clip = CGRect(x: x, y: o.top - line, width: table.drawableWidth, height: frame.height + 2 * line)
      let outline = Item.stroke(
        border.insetBy(dx: line / 2, dy: line / 2), radius: radius - line / 2, Ink(.hair), width: line)
      items.append(.clip(clip, inner + lines + [outline]))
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
      display: display, lines: lines.map { $0.moved(by: dy) }, frame: frame.offsetBy(dx: 0, dy: dy), widest: widest,
      hang: hang)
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
    case .group(var space, let inner):
      space.origin = m(space.origin)
      return .group(space, inner)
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
