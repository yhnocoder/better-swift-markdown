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
  var spaceAbove: CGFloat = 0
  var shift: CGFloat = 0
  var fit = RowFit.natural
  var cellEnds: [Int]?

  var line: (text: TextBlock, line: TextBlock.Line)? {
    guard case .line(let text, let line)? = content.first else { return nil }
    return (text, line)
  }

  var isEmpty: Bool { content.isEmpty && height == 0 }
}

struct SetTable {
  let columnWidths: [CGFloat]
  let columnLines: [CGFloat]
  let total: CGFloat
  let drawableWidth: CGFloat
  let scale: CGFloat
  let fit: RowFit

  init(_ table: PreparedTable, width: RowWidth, fitting: Fitting? = nil) {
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
    let size = CGSize(width: total, height: 0)
    scale = fitting?.scale(of: size, in: available) ?? 1
    fit = RowFit(scale: scale, atLeast: fitting?.scales.table ?? 1, natural: size)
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

struct RowStart {
  var characters: [Int] = []
  var previousLine: LineEnding?
  var rooms: TextRooms?

  func line(ofCell cell: Int = 0) -> LineStart {
    LineStart(character: characters[safe: cell] ?? 0, previousLine: previousLine)
  }
}

struct RowSetter {
  let width: RowWidth
  var overflow = Overflow.allow
  var fitting: Fitting?

  func rows(of leaf: Leaf, table: (PreparedTable, SetTable)?, from start: RowStart = RowStart()) -> LeafRows {
    let x = leaf.insets.left
    let width = width.inset(by: leaf.insets.left + leaf.insets.right)
    switch leaf.content {
    case .text(let text):
      let block = set(text, x: x, width: width, from: start.line(), rooms: start.rooms)
      return LeafRows(rows: Self.rows(of: block), widest: text.holdsCaret ? x + block.widest : 0)
    case .codeLine(let line, let wraps):
      let first = start.line()
      let breaks = wraps ? Self.breaks(line, width.lineLimit, from: first.character) : .newlinesOnly
      let block = set(line.text, x: x, width: width, breaks: breaks, from: first)
      return LeafRows(rows: Self.rows(of: block), widest: x + block.widest + leaf.insets.right)
    case .diagram(let diagram):
      return LeafRows(rows: row(diagram, x: x, width: width).map { [$0] } ?? [Row()])
    case .formula(let formula, let hasLetters, let color, let padding):
      return LeafRows(rows: [row(formula, hasLetters: hasLetters, color: color, padding: padding, x: x, width: width)])
    case .tableRow(_, let row):
      guard let (table, set) = table else { return LeafRows(rows: [Row()]) }
      return LeafRows(
        rows: tableRows(row, of: table, set, x: x, width: width, from: start.characters), widest: x + set.total)
    case .rule:
      let line = Item.fill(CGRect(x: x, y: 0, width: width.extent, height: 1), radius: 0, Ink(.hair))
      return LeafRows(rows: [Row(height: 1, content: [.item(line)])])
    case .empty:
      return LeafRows(rows: [Row()])
    }
  }

  private static func rows(of block: TextBlock) -> [Row] {
    var bottom: CGFloat = 0
    return block.lines.map { l in
      let line = l.moved(by: -l.top)
      defer { bottom = l.top + l.height }
      var row = Row(height: l.height, content: [.line(block, line)] + atoms(line).map { .item($0) })
      row.spaceAbove = l.top - bottom
      row.shift = l.shift
      for atom in l.painted.atoms { row.fit = row.fit.worse(atom.box.fit) }
      return row
    }
  }

  private static func breaks(_ line: PreparedCode.Line, _ limit: CGFloat?, from start: Int) -> LineBreaks {
    var first = 0
    var unit = 0
    while unit < start, first < line.characterUTF16Lengths.count {
      unit += line.characterUTF16Lengths[first]
      first += 1
    }
    var units = line.characterUTF16Lengths[first...]
    return .given(
      CodeLines.cuts(Array(line.characterAdvances[first...]), width: limit ?? .infinity).map { n in
        defer { units = units.dropFirst(n) }
        return units.prefix(n).reduce(0, +)
      })
  }

  private func fitted(_ t: PreparedText, in width: RowWidth) -> DisplayText {
    let limits = fitting.map { ImageLimits(height: $0.height, minimumScale: $0.scales.image) }
    var d = t.display.laid(in: width.outer, shareOf: width.outer, limits: limits)
    guard let limit = width.lineLimit else { return d }
    if overflow == .fit {
      d = d.fittingDisplayFormulas { limit - t.setting.indent(ofLineWithFormulaAt: $0) }
    }
    guard let fitting, d.holdsAtoms else { return d }
    return d.fittingAtoms { atom, location in
      guard atom.isShrinkable else { return atom }
      let size = CGSize(width: atom.width, height: atom.ascent + atom.descent)
      let room = overflow == .fit ? limit - t.setting.indent(ofLineWithFormulaAt: location) : .infinity
      let scale = fitting.scale(of: size, in: room)
      let minimum = atom.center ? fitting.scales.math : fitting.scales.inline
      let fit = RowFit(scale: scale, atLeast: minimum, natural: size)
      return fit == .natural ? atom : atom.scaled(by: scale, fit: fit)
    }
  }

  private func set(
    _ t: PreparedText, x: CGFloat, width: RowWidth, breaks: LineBreaks = .fitting, from start: LineStart = LineStart(),
    rooms: TextRooms? = nil
  ) -> TextBlock {
    Self.set(t, fitted(t, in: width), x: x, width: width, breaks: breaks, from: start, rooms: rooms)
  }

  private static func set(
    _ t: PreparedText, _ d: DisplayText, x: CGFloat, width: RowWidth, breaks: LineBreaks = .fitting,
    from start: LineStart = LineStart(), rooms: TextRooms? = nil
  ) -> TextBlock {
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
      limit: t.display.dependsOnWidth ? width.outer : width.lineLimit, breaks: breaks, start: start,
      strut: LineSize(above: Double(strutAbove), below: Double(lh - strutAbove)), rooms: rooms)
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
      if let room = line.room { top = room.top }
      let extent = line.room?.width ?? extent
      let shift = line.room?.left ?? 0
      let blank = max(0, extent - line.indent - line.width)
      let left =
        switch alignment {
        case .left, .justified: x + shift + line.indent
        case .center: x + shift + line.indent + blank / 2
        case .right: x + shift + line.indent + blank
        }
      hang = max(hang, left + line.width + line.hang - (x + shift + extent))
      lines.append(
        .init(
          painted: line.painted, origin: CGPoint(x: left, y: top + above), top: top, height: above + below,
          range: line.range, ending: line.ending, shift: shift))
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
        if figure.broken != nil {
          out.append(
            a.box.scaled(
              .figure(figure, CGRect(x: 0, y: -figure.height / 2, width: figure.width, height: figure.height)),
              .figure(figure, CGRect(x: x, y: top, width: figure.width, height: figure.height)),
              at: CGPoint(x: x, y: l.origin.y - mid)))
        } else if figure.caption != nil {
          out.append(.figure(figure, CGRect(x: x, y: top, width: figure.width, height: figure.height)))
        }
      case .annot(let box):
        out.append(
          a.box.scaled(
            .annot(box, CGPoint(x: 0, y: -box.baseline)), .annot(box, CGPoint(x: x, y: l.origin.y - box.baseline)),
            at: CGPoint(x: x, y: l.origin.y)))
      case .ref(let box):
        out.append(
          a.box.scaled(.ref(box, .zero), .ref(box, CGPoint(x: x, y: l.origin.y)), at: CGPoint(x: x, y: l.origin.y)))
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
      let b = set(t, t.display, x: 0, width: .natural(filling: nil), breaks: .newlinesOnly)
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

  private func row(_ d: PreparedDiagram, x: CGFloat, width: RowWidth) -> Row? {
    guard case .ok(let w, let h, let paths, let texts) = d.result(in: width.outer) else { return nil }
    let natural = CGSize(width: w, height: h)
    let preferred = d.preferredScale(of: natural)
    let size = CGSize(width: natural.width * preferred, height: natural.height * preferred)
    let scale = fitting?.scale(of: size, in: overflow == .fit ? width.lineLimit : nil) ?? 1
    let drawn = CGSize(width: size.width * scale, height: size.height * scale)
    let frame = CGRect(x: x + max(0, (width.extent - drawn.width) / 2), y: 0, width: drawn.width, height: drawn.height)
    let clip = CGRect(x: x, y: 0, width: width.extent, height: frame.height)
    let diagram: Item =
      preferred * scale == 1
      ? .diagram(paths, texts, frame)
      : .group(
        LocalSpace(origin: frame.origin, scale: preferred * scale),
        [.diagram(paths, texts, CGRect(origin: .zero, size: natural))])
    var row = Row(height: frame.height, content: [.item(.clip(clip, [diagram]))])
    row.fit = RowFit(scale: scale, atLeast: fitting?.scales.diagram ?? 1, natural: size)
    return row
  }

  private func row(
    _ sized: SizedFormula, hasLetters: Bool, color: Ink, padding: CGFloat, x: CGFloat, width: RowWidth
  ) -> Row {
    var size = sized.size
    var formula = sized.formula
    var fit = RowFit.natural
    var rightEdge = CGFloat.infinity
    if overflow == .fit, let limit = width.lineLimit {
      let ems = Double(limit / size)
      formula = formula.fitted(inEms: ems)
      rightEdge = CGFloat(formula.widthLeftByTag(of: ems)) * size
    }
    if let fitting {
      let line = KaTeXDisplayLine(formula.picture, size: size, hasLetters: hasLetters)
      let natural = CGSize(
        width: CGFloat(formula.widthWithTag) * size, height: line.above + line.below)
      let scale = fitting.lowered(by: 2 * padding).scale(of: natural, in: overflow == .fit ? width.lineLimit : nil)
      fit = RowFit(scale: scale, atLeast: fitting.scales.math, natural: natural)
      size *= scale
      if scale < 1, let limit = width.lineLimit {
        rightEdge = CGFloat(formula.widthLeftByTag(of: Double(limit / size))) * size
      }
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
    row.fit = fit
    if let tag = formula.tag {
      let origin = CGPoint(x: x + width.extent - CGFloat(tag.width) * size, y: baseline)
      row.content.append(.item(.math(tag, size: size, origin: origin, color: color)))
    }
    return row
  }

  private func tableRows(
    _ r: Int, of t: PreparedTable, _ set: SetTable, x: CGFloat, width: RowWidth, from start: [Int]
  ) -> [Row] {
    let line = BlockLeaves.tableLine
    let limit = fitting.map { $0.height / set.scale - 2 * line } ?? .infinity
    var whole = row(r, of: t, set, x: x, width: width, from: start, limit: .infinity).row
    var fit = set.fit
    if case .tooLarge(let size) = fit, let minimum = fitting?.scales.table {
      fit = .tooLarge(CGSize(width: size.width, height: (smallestHeight(r, of: t, set) + 2 * line) * minimum))
    }
    whole.fit = fit.worse(whole.fit)
    guard whole.height > limit else { return [whole] }
    var rows: [Row] = []
    var start = start
    while true {
      let (slice, ends) = row(r, of: t, set, x: x, width: width, from: start, limit: limit)
      var row = slice
      row.fit = fit.worse(.split).worse(slice.fit)
      guard let ends else { return rows + [row] }
      guard ends != start, zip(ends, start.isEmpty ? ends.map { _ in 0 } : start).contains(where: { $0 > $1 }) else {
        whole.fit = .tooLarge(
          CGSize(width: set.total * set.scale, height: (smallestHeight(r, of: t, set) + 2 * line) * set.scale))
        return rows + [whole]
      }
      row.cellEnds = ends
      rows.append(row)
      start = ends
    }
  }

  private func smallestHeight(_ r: Int, of t: PreparedTable, _ set: SetTable) -> CGFloat {
    t.cells[r].reduce(0) { max($0, $1.lineHeightRatio * $1.style.size) } + 2 * t.cellPadding.vertical
  }

  func repeatedHeader(of t: PreparedTable, _ set: SetTable, x: CGFloat, width: RowWidth) -> Row {
    var row = row(0, of: t, set, x: x, width: width, from: [], limit: .infinity, isRepeated: true).row
    let items = row.content.compactMap { if case .item(let item) = $0 { item } else { nil } }
    row.content = [.item(.group(LocalSpace(isRepeated: true), items))]
    return row
  }

  private func row(
    _ r: Int, of t: PreparedTable, _ set: SetTable, x: CGFloat, width: RowWidth, from start: [Int], limit: CGFloat,
    isRepeated: Bool = false
  ) -> (row: Row, ends: [Int]?) {
    let (pv, ph) = t.cellPadding
    let line = BlockLeaves.tableLine
    var cell = self
    cell.fitting = fitting.map { Fitting(height: $0.height / set.scale - 2 * line - 2 * pv, scales: $0.scales) }
    var cx = x + line
    var height: CGFloat = 0
    var texts: [TextBlock] = []
    var ends: [Int] = []
    var fit = RowFit.natural
    for (c, (text, columnWidth)) in zip(t.cells[r], set.columnWidths).enumerated() {
      defer { cx += columnWidth + 2 * ph + line }
      let laid = text.laid(
        in: min(columnWidth, width.lineLimit ?? .infinity), shareOf: width.outer,
        limits: cell.fitting.map { ImageLimits(height: $0.height, minimumScale: $0.scales.image) })
      let first = start[safe: c] ?? 0
      let length = laid.display.string.length
      if first > 0, first >= length {
        ends.append(length)
        continue
      }
      let block = cell.set(
        laid, x: cx + ph, width: .limited(columnWidth), from: LineStart(character: first)
      ).keepingLines(within: limit - 2 * pv).moved(by: pv)
      ends.append(block.lines.last.map { NSMaxRange($0.range) } ?? first)
      height = max(height, block.frame.height + 2 * pv)
      if !block.lines.isEmpty { texts.append(block) }
      for atom in block.lines.flatMap(\.painted.atoms) {
        fit = fit.worse(atom.box.fit.inCell(padding: pv + line, ofTable: set.total, scale: set.scale))
      }
    }
    let isWhole = zip(ends, t.cells[r]).allSatisfy { $0 >= $1.display.string.length }
    if isWhole, start.isEmpty, let h = t.sizesSetByHand?.rows?[safe: r] ?? nil { height = max(height, CGFloat(h)) }
    var items = texts.map { Item.text($0) } + texts.flatMap { $0.lines.flatMap(Self.atoms) }
    if r == 0 {
      let background = CGRect(x: x + line, y: 0, width: set.total - 2 * line, height: height)
      items.insert(
        isRepeated || !start.isEmpty
          ? .fill(background, radius: 0, Ink(.fill)) : .header(background, radius: t.radius - line, Ink(.fill)), at: 0)
    }
    var row = Row(height: height, content: items.map { .item($0) })
    row.fit = fit
    return (row, isWhole ? nil : ends)
  }
}

struct BlockRows {
  let block: BlockLeaves
  let width: RowWidth
  let leaves: [LeafRows]
  let tables: [SetTable]
  func table(of cover: Cover) -> (PreparedTable, SetTable)? {
    guard case .table(let index) = cover.kind else { return nil }
    return (block.tables[index], tables[index])
  }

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
  let items: [Item]
  let images: [MarkdownImageSlot]
  let bottom: CGFloat

  init(_ rows: BlockRows, at top: CGFloat) {
    var placer = RowPlacer(width: rows.width, at: top)
    let covers = rows.block.covers
    var next = 0
    for (i, leaf) in rows.leaves.enumerated() {
      placer.leave(rows.block.leaves[i].gapBefore)
      if case .tableRow(let table, let row) = rows.block.leaves[i].content, row > 0 {
        placer.separate(rows.tables[table], x: rows.block.leaves[i].insets.left)
      }
      while next < covers.count, covers[next].leaves.lowerBound == i {
        placer.open(covers[next], rows.table(of: covers[next]))
        next += 1
      }
      for row in leaf.rows { placer.place(row) }
      while let last = placer.innermost, last.leaves.upperBound == i + 1 { placer.close() }
    }
    (items, images, bottom) = placer.finished()
  }
}

struct RowPlacer {
  private struct Open {
    let cover: Cover
    let table: (prepared: PreparedTable, set: SetTable)?
    let isCutAbove: Bool
    let top: CGFloat
    let firstItem: Int
    let outerTop: CGFloat
    var scale: CGFloat { table?.set.scale ?? 1 }
  }

  private let width: RowWidth
  private var items: [Item] = []
  private(set) var bottom: CGFloat
  private var open: [Open] = []
  private var text: (source: TextBlock, at: Int, lines: [TextBlock.Line])?

  init(width: RowWidth, at top: CGFloat) {
    self.width = width
    bottom = top
  }

  var innermost: Cover? { open.last?.cover }

  var outerBottom: CGFloat { outer(bottom) }

  private func outer(_ y: CGFloat) -> CGFloat {
    guard let last = open.last, last.scale != 1 else { return y }
    return last.outerTop + y * last.scale
  }

  func finished() -> (items: [Item], images: [MarkdownImageSlot], bottom: CGFloat) {
    var done = self
    done.endText()
    return (done.items, done.items.imageSlots, done.bottom)
  }

  mutating func leave(_ space: CGFloat) { bottom += space }

  mutating func separate(_ table: SetTable, x: CGFloat) {
    endText()
    let line = BlockLeaves.tableLine
    let separator = CGRect(x: x + line, y: bottom - line, width: table.total - 2 * line, height: line)
    items.append(.fill(separator, radius: 0, Ink(.hair)))
  }

  mutating func place(_ row: Row) {
    bottom += row.spaceAbove
    for c in row.content { place(c, at: bottom) }
    bottom += row.height
  }

  private mutating func place(_ c: Row.Content, at y: CGFloat) {
    switch c {
    case .item(let item):
      items.append(item.moved(by: y))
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
    guard let t = text else { return }
    items[t.at] = .text(t.source.holding(t.lines))
    text = nil
  }

  mutating func open(
    _ cover: Cover, _ table: (PreparedTable, SetTable)?, isCut: Bool = false, markerShift: CGFloat = 0
  ) {
    endText()
    let isScaled = table.map { $0.1.scale != 1 } ?? false
    open.append(
      Open(
        cover: cover, table: table, isCutAbove: isCut, top: isScaled ? 0 : bottom, firstItem: items.count,
        outerTop: bottom))
    if isScaled { bottom = 0 }
    if case .listItem(let marker, _) = cover.kind, !isCut {
      items.append(RowSetter.marker(marker, at: cover.x + markerShift).moved(by: bottom))
    }
    bottom += isCut ? cover.paddingWhereCut.top : cover.padding.top
  }

  private mutating func removeItems(from first: Int) -> [Item] {
    let removed = Array(items[first...])
    items.removeSubrange(first...)
    return removed
  }

  mutating func close(isCut: Bool = false) {
    endText()
    guard let o = open.popLast() else { return }
    bottom += isCut ? o.cover.paddingWhereCut.bottom : o.cover.padding.bottom
    let x = o.cover.x
    let frame = CGRect(x: x, y: o.top, width: width.inset(by: x).extent, height: bottom - o.top)
    let isWhole = !isCut && !o.isCutAbove
    let corners = { (radius: CGFloat) in Corners(top: o.isCutAbove ? 0 : radius, bottom: isCut ? 0 : radius) }
    switch o.cover.kind {
    case .space:
      break
    case .listItem(_, let minimumHeight):
      if isWhole { bottom = max(bottom, o.top + minimumHeight) }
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
      items.append(
        isWhole
          ? .fill(frame, radius: radius, Ink(.codeBlock)) : .cut(frame, corners(radius), Ink(.codeBlock), border: nil))
      items.append(.clip(frame, inner))
    case .table:
      guard let (prepared, table) = o.table else { break }
      let line = BlockLeaves.tableLine
      let inner = removeItems(from: o.firstItem)
      let border = CGRect(x: x, y: o.top, width: table.total, height: frame.height)
      let lines = table.columnLines.map {
        Item.fill(
          CGRect(x: x + $0, y: o.top + line, width: line, height: frame.height - 2 * line), radius: 0, Ink(.hair))
      }
      let clip = CGRect(x: x, y: o.top - line, width: table.drawableWidth, height: frame.height + 2 * line)
      let edge = border.insetBy(dx: line / 2, dy: line / 2)
      let radius = prepared.radius - line / 2
      let outline: Item =
        isWhole
        ? .stroke(edge, radius: radius, Ink(.hair), width: line) : .cut(edge, corners(radius), Ink(.hair), border: line)
      items.append(.clip(clip, inner + lines + [outline]))
    }
    guard o.scale != 1 else { return }
    let inner = removeItems(from: o.firstItem)
    items.append(.group(LocalSpace(origin: CGPoint(x: x * (1 - o.scale), y: o.outerTop), scale: o.scale), inner))
    bottom = o.outerTop + bottom * o.scale
  }
}

extension Cover {
  var paddingWhereCut: (top: CGFloat, bottom: CGFloat) {
    switch kind {
    case .space, .listItem, .quote: (0, 0)
    case .panel, .frame, .table: padding
    }
  }
}

struct Corners: Hashable {
  var top: CGFloat
  var bottom: CGFloat
}

extension TextBlock.Line {
  func moved(by dy: CGFloat) -> TextBlock.Line {
    .init(
      painted: painted, origin: CGPoint(x: origin.x, y: origin.y + dy), top: top + dy, height: height, range: range,
      ending: ending, shift: shift)
  }
}

extension TextBlock {
  func holding(_ lines: [Line]) -> TextBlock {
    guard let first = lines.first, let last = lines.last else { return self }
    let block = TextBlock(
      display: display, lines: lines,
      frame: CGRect(x: frame.minX, y: first.top, width: frame.width, height: last.top + last.height - first.top),
      widest: widest, hang: hang)
    block.caret = caret
    return block
  }

  func keepingLines(within height: CGFloat) -> TextBlock {
    let kept = lines.prefix { $0.top + $0.height <= height }
    if kept.count == lines.count { return self }
    let block = TextBlock(
      display: display, lines: Array(kept),
      frame: CGRect(
        x: frame.minX, y: frame.minY, width: frame.width, height: kept.last.map { $0.top + $0.height } ?? 0),
      widest: widest, hang: hang)
    block.caret = caret
    return block
  }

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
    case .cut(let r, let corners, let c, let border): return .cut(m(r), corners, c, border: border)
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
