import CoreGraphics
import Foundation
import MarkdownCore
import TypesetCore

struct ColumnSpace {
  var x: CGFloat
  var top: CGFloat
  var width: CGFloat
  var height: CGFloat
  var fullHeight: CGFloat
  var isLastInRegion: Bool
  var obstacles: [CGRect] = []

  var size: ColumnSize { ColumnSize(width: width, height: fullHeight) }

  func clearTop(from top: CGFloat, height: CGFloat) -> CGFloat {
    TextRooms(obstacles: obstacles, width: width, narrowestLine: width)?.room(from: top, height: height).top ?? top
  }

  func holds(height needed: CGFloat) -> Bool {
    heightNeeded(below: 0, forFoot: needed) <= height + ColumnFiller.tolerance
  }

  func heightNeeded(below top: CGFloat, forFoot foot: CGFloat) -> CGFloat {
    foot > 0 ? clearTop(from: top, height: foot) + foot : top
  }

  func lowestTop(height needed: CGFloat) -> CGFloat {
    guard needed > 0 else { return height }
    return obstacles.sorted { $0.maxY > $1.maxY }.reduce(height - needed) { top, obstacle in
      obstacle.maxY > top + ColumnFiller.tolerance && obstacle.minY < top + needed - ColumnFiller.tolerance
        ? obstacle.minY - needed : top
    }
  }
}

struct FlowRow {
  let start: TextCursor
  let next: TextCursor
  var row: Row
  let source: Range<Int>
  var facts: ColumnRow
  var left: CGFloat = 0
  var gap: CGFloat = 0
  var skip: CGFloat = 0
  var scale: CGFloat = 1
  var table: (PreparedTable, SetTable)?
  var continuing: [Cover] = []
  var opening: [Cover] = []
  var closing = 0
  var stillOpen = 0
  var separatesTableRow = false
  var repeatedHeader: Row?
  var linesLeftInLeaf = 0
  var isForced = false
  var isDrawnWhole = false
  var isFormula = false

  var neededSize: CGSize {
    if case .tooLarge(let size) = row.fit { return size }
    return CGSize(width: 0, height: facts.heightAlone)
  }

  var countsAsBodyLine: Bool { facts.role == .bodyLine && (row.cellEnds == nil || start.position == nil) }
}

struct SideFigure {
  let block: Int
  let origin: CGPoint
  let figure: SetFigure
  let firstRow: Int
}

struct SetFigure {
  let rows: [FlowRow]
  let size: CGSize
  let fit: RowFit
}

final class ColumnRows {
  enum End {
    case limit
    case explicitBreak(Break)
  }

  private let flow: FlowReader
  private let column: ColumnSpace
  private let later: [ColumnSpace]
  private let limit: Int?
  private let keepsBlocksWhole: Bool
  private let isForced: Bool
  private let elsewhere: Set<Int>
  private var cursor: TextCursor
  private var waitingSides: [Int]
  private var ownRowFigures: Set<Int>
  private var obstacles: [CGRect]
  private var tops: [Int: CGFloat] = [:]
  private var leafRows: (rows: [Row], at: Int, isFirst: Bool)?
  private(set) var rows: [FlowRow] = []
  private(set) var sides: [SideFigure] = []
  private(set) var end: (cursor: TextCursor, reason: End)?
  private(set) var tooLarge: OversizedItem?

  init(
    _ flow: FlowReader, from cursor: TextCursor, in column: ColumnSpace, later: [ColumnSpace] = [], limit: Int?,
    elsewhere: Set<Int> = [], sides: [Int] = [], ownRowFigures: Set<Int> = [], keepsBlocksWhole: Bool = false,
    isForced: Bool = false
  ) {
    self.flow = flow
    self.column = column
    self.later = later
    self.limit = limit
    self.elsewhere = elsewhere
    self.cursor = cursor
    self.keepsBlocksWhole = keepsBlocksWhole
    self.isForced = isForced
    self.ownRowFigures = ownRowFigures
    waitingSides = sides
    obstacles = column.obstacles
  }

  func row(at index: Int, top: CGFloat) -> FlowRow? {
    if index < rows.count { return rows[index] }
    guard end == nil, tooLarge == nil, let row = makeRow(at: top) else { return nil }
    rows.append(row)
    return row
  }

  func linesLeftInParagraph(after index: Int) -> Int {
    let row = rows[index]
    guard let next = later.first, row.next.position != nil else { return row.linesLeftInLeaf }
    let content = flow.block(row.start.block).leaves.leaves[row.start.leaf]
    guard case .text(let text) = content.content else { return row.linesLeftInLeaf }
    let isBrokenTheSame =
      next.size == column.size && obstacles.isEmpty && next.obstacles.isEmpty && text.setting.lineBreaking != .balanced
    if isBrokenTheSame { return row.linesLeftInLeaf }
    return flow.rows(of: row.next.leaf, in: row.next.block, from: row.next.position, column: next.size).rows.count
  }

  private func makeRow(at top: CGFloat) -> FlowRow? {
    while true {
      if let made = leafRows, made.at < made.rows.count { return nextRow(at: top) }
      flow.reach(cursor.block)
      if flow.isOver(at: cursor.block, limit: limit) {
        if leaveSidesOnTheirOwnRows() { continue }
        end = (cursor, .limit)
        return nil
      }
      let block = cursor.block
      if cursor.isAtBlockStart {
        let rule = flow.rule(of: block).breakBefore
        if rule != .none, !rows.isEmpty {
          if leaveSidesOnTheirOwnRows() { continue }
          end = (cursor, .explicitBreak(rule))
          return nil
        }
        switch ownRowFigures.contains(block) ? .inline : flow.placement(of: block) {
        case .inline: break
        case .top, .bottom:
          cursor = TextCursor(block: block + 1)
          continue
        case .wrap(_, let width, let spacing):
          if !elsewhere.contains(block), !flow.hasRoom(beside: width, spacing, in: column.width) {
            ownRowFigures.insert(block)
            break
          }
          if !elsewhere.contains(block) { waitingSides.append(block) }
          cursor = TextCursor(block: block + 1)
          continue
        }
      }
      beginLeaf(at: top)
    }
  }

  private func leaveSidesOnTheirOwnRows() -> Bool {
    let reached = waitingSides.filter { !elsewhere.contains($0) }
    guard let first = reached.first else { return false }
    ownRowFigures.formUnion(reached)
    waitingSides.removeAll { reached.contains($0) }
    cursor = TextCursor(block: first)
    return true
  }

  private func placeSides(from top: CGFloat) {
    for block in waitingSides {
      guard case .wrap(let side, let width, let spacing) = flow.placement(of: block) else { continue }
      let figure = flow.figure(block, in: ColumnSize(width: min(width, column.width), height: column.fullHeight))
      let size = CGSize(width: min(width, column.width), height: figure.size.height)
      let x = side == .left ? 0 : column.width - size.width
      let free = obstacles.clearTop(from: top, for: size, x: x)
      guard figure.fit.rank < 2 || isForced, free + size.height <= column.height + ColumnFiller.tolerance else {
        continue
      }
      sides.append(
        SideFigure(block: block, origin: CGPoint(x: x, y: free), figure: figure, firstRow: rows.count))
      obstacles.append(
        CGRect(x: side == .left ? 0 : x - spacing, y: free, width: size.width + spacing, height: size.height))
    }
    waitingSides = []
  }

  private struct Edges {
    var gap: CGFloat
    var opening: [Int]
    var continuing: [Int]
    var above: CGFloat
    var aboveWhereCut: CGFloat
  }

  private func edges(of leaf: Leaf, _ facts: FlowBlock.LeafFacts, in block: FlowBlock, scale: CGFloat) -> Edges {
    let covers = block.leaves.covers
    let opening = cursor.position == nil ? facts.covers.filter { covers[$0].leaves.lowerBound == cursor.leaf } : []
    let continuing = Array(facts.covers.dropLast(opening.count))
    var gap = leaf.gapBefore
    if cursor.isAtBlockStart, let last = rows.last { gap += flow.gap(after: last.start.block, before: cursor.block) }
    return Edges(
      gap: gap, opening: opening, continuing: continuing,
      above: opening.reduce(0) { $0 + covers[$1].scaled(covers[$1].padding.top, by: scale) },
      aboveWhereCut: continuing.reduce(0) { $0 + covers[$1].scaled(covers[$1].paddingWhereCut.top, by: scale) })
  }

  private func table(of leaf: Leaf) -> (PreparedTable, SetTable)? {
    guard case .tableRow(let index, _) = leaf.content else { return nil }
    return flow.table(index, of: cursor.block, in: column.width - leaf.insets.left - leaf.insets.right)
  }

  private func beginLeaf(at top: CGFloat) {
    let block = flow.block(cursor.block)
    let leaf = block.leaves.leaves[cursor.leaf]
    let facts = block.facts[cursor.leaf]
    let edges = self.edges(of: leaf, facts, in: block, scale: table(of: leaf)?.1.scale ?? 1)
    let gap = rows.isEmpty ? edges.aboveWhereCut : edges.gap
    if !waitingSides.isEmpty { placeSides(from: top + gap) }
    let textTop = top + gap + edges.above
    let rooms =
      facts.narrowsBesideFigures
      ? TextRooms(
        obstacles: obstacles.map { $0.offsetBy(dx: 0, dy: -textTop) }, width: column.width,
        insets: leaf.insets.left + leaf.insets.right, narrowestLine: flow.narrowestLine) : nil
    let made = flow.rows(
      of: cursor.leaf, in: cursor.block, from: cursor.position, column: column.size, rooms: rooms)
    leafRows = (made.rows, 0, true)
  }

  private func nextRow(at top: CGFloat) -> FlowRow? {
    guard let made = leafRows else { return nil }
    var row = made.rows[made.at]
    let block = flow.block(cursor.block)
    let leaf = block.leaves.leaves[cursor.leaf]
    let facts = block.facts[cursor.leaf]
    let table = self.table(of: leaf)
    let scale = table?.1.scale ?? 1
    let covers = block.leaves.covers
    let isLastOfLeaf = made.at == made.rows.count - 1
    let isFirstOfColumn = rows.isEmpty
    let edges =
      made.isFirst || isFirstOfColumn
      ? self.edges(of: leaf, facts, in: block, scale: scale)
      : Edges(gap: 0, opening: [], continuing: facts.covers, above: 0, aboveWhereCut: 0)

    let next = nextCursor(after: row, isLastOfLeaf: isLastOfLeaf, in: block)
    var out = FlowRow(
      start: cursor, next: next, row: row, source: source(of: row, leaf), facts: ColumnRow(height: 0))
    let isTableRowBelowAnother = table != nil && made.isFirst && edges.opening.isEmpty && cursor.position == nil
    out.left = leaf.insets.left
    out.gap = edges.gap
    out.separatesTableRow = isTableRowBelowAnother && !isFirstOfColumn
    out.scale = scale
    out.table = table
    out.opening = edges.opening.map { covers[$0] }
    switch leaf.content {
    case .formula: (out.isDrawnWhole, out.isFormula) = (true, true)
    case .diagram, .rule: out.isDrawnWhole = true
    case .text, .codeLine, .tableRow, .empty: break
    }
    out.linesLeftInLeaf = made.rows.count - made.at - 1

    var above = edges.above
    var aboveWhereCut = isFirstOfColumn ? edges.aboveWhereCut : 0
    if isFirstOfColumn {
      out.continuing = edges.continuing.map { covers[$0] }
      if let table, case .table? = out.continuing.last?.kind, case .tableRow(_, let r) = leaf.content, r > 0 {
        let header = flow.setter(for: cursor.block, in: column.size).repeatedHeader(
          of: table.0, table.1, x: leaf.insets.left,
          width: .limited(column.width).inset(by: leaf.insets.left + leaf.insets.right))
        let height = (header.height + BlockLeaves.tableLine) * scale
        let line = BlockLeaves.tableLine * scale
        let needed = aboveWhereCut + height + row.height * scale
        if freeTop(from: top, height: needed) + needed + line <= column.height + ColumnFiller.tolerance {
          out.repeatedHeader = header
          aboveWhereCut += height
        }
      }
    }
    let gap = isFirstOfColumn ? 0 : edges.gap * (isTableRowBelowAnother ? scale : 1)
    let start = top + aboveWhereCut + gap
    if made.isFirst {
      out.skip = row.spaceAbove
      if !facts.narrowsBesideFigures {
        let whole = aboveWhereCut + above + row.height * scale
        out.skip = freeTop(from: start - aboveWhereCut, height: whole) - (start - aboveWhereCut)
      }
      row.spaceAbove = 0
    } else if !facts.narrowsBesideFigures {
      row.spaceAbove += (freeTop(from: start, height: row.height * scale) - start) / scale
    }
    above += out.skip + row.spaceAbove * scale
    out.row = row

    var y = start + out.skip
    for c in edges.opening {
      tops[cursor.block << 24 | c] = y
      y += covers[c].scaled(covers[c].padding.top, by: scale)
    }
    let bottom = start + above + row.height * scale
    var closed = bottom
    let isClosing = isLastOfLeaf && row.cellEnds == nil
    let closing = isClosing ? facts.covers.filter { covers[$0].leaves.upperBound == cursor.leaf + 1 } : []
    for c in closing.reversed() {
      closed += covers[c].scaled(covers[c].padding.bottom, by: scale)
      if case .listItem(_, let minimumHeight) = covers[c].kind, let top = tops[cursor.block << 24 | c] {
        closed = max(closed, top + minimumHeight)
      }
    }
    out.closing = closing.count
    out.stillOpen = facts.covers.count - closing.count
    let belowWhereCut = facts.covers.prefix(out.stillOpen).reduce(0) {
      $0 + covers[$1].scaled(covers[$1].paddingWhereCut.bottom, by: scale)
    }
    out.facts = ColumnRow(
      gapBefore: Double(gap), height: Double(row.height * scale),
      padding: .init(above: Double(above), below: Double(closed - bottom)),
      paddingAtCut: .init(above: Double(aboveWhereCut), below: Double(belowWhereCut)), role: facts.role)
    addRules(to: &out, facts, leaf, in: block, isLastOfLeaf: isLastOfLeaf)

    if isBetterLater(row) {
      out.facts.height = .infinity
    } else if case .tooLarge(let size) = row.fit {
      if isForced {
        out.isForced = true
      } else {
        tooLarge = OversizedItem(source: out.source, neededSize: size)
        out.facts.height = .infinity
      }
    }
    leafRows = isLastOfLeaf ? nil : (made.rows, made.at + 1, false)
    cursor = next
    return out
  }

  private func freeTop(from top: CGFloat, height: CGFloat) -> CGFloat {
    TextRooms(obstacles: obstacles, width: column.width, narrowestLine: column.width)?
      .room(from: top, height: height).top ?? top
  }

  private func isBetterLater(_ row: Row) -> Bool {
    guard row.fit != .natural else { return false }
    return later.contains { column in
      guard column.size != self.column.size else { return false }
      let there = flow.rows(of: cursor.leaf, in: cursor.block, from: cursor.position, column: column.size)
      guard let first = there.rows.first else { return true }
      return first.fit.rank < row.fit.rank && column.holds(height: first.height)
    }
  }

  private func nextCursor(after row: Row, isLastOfLeaf: Bool, in block: FlowBlock) -> TextCursor {
    if let ends = row.cellEnds {
      return TextCursor(block: cursor.block, leaf: cursor.leaf, position: LeafPosition(characters: ends))
    }
    if !isLastOfLeaf, let line = row.line?.line {
      let position = LeafPosition(characters: [NSMaxRange(line.range)], previousLine: line.ending)
      return TextCursor(block: cursor.block, leaf: cursor.leaf, position: position)
    }
    return cursor.leaf + 1 < block.leaves.leaves.count
      ? TextCursor(block: cursor.block, leaf: cursor.leaf + 1) : TextCursor(block: cursor.block + 1)
  }

  private func source(of row: Row, _ leaf: Leaf) -> Range<Int> {
    guard let (text, line) = row.line, text.caret else { return leaf.source }
    let ends = text.display.sourceEnds
    guard line.range.length > 0, let last = ends[safe: NSMaxRange(line.range) - 1] else {
      return text.display.endSource..<text.display.endSource
    }
    let first = text.display.toSource[line.range.location]
    return first..<max(first, last)
  }

  private func addRules(
    to row: inout FlowRow, _ facts: FlowBlock.LeafFacts, _ leaf: Leaf, in block: FlowBlock, isLastOfLeaf: Bool
  ) {
    let rule = flow.rule(of: row.start.block)
    let isLastOfBlock = row.next.isAtBlockStart
    if facts.isParagraph { row.facts.paragraph = row.start.block << 24 | row.start.leaf }
    if facts.role == .heading { row.facts.linesNeededAfter = flow.options.keep.linesAfterHeading }
    if facts.staysWhole, !isLastOfLeaf { row.facts.isKeptWithNext = true }
    if rule.keepTogether || keepsBlocksWhole, !isLastOfBlock { row.facts.isKeptWithNext = true }
    if rule.keepWithNext, isLastOfBlock { row.facts.linesNeededAfter = max(1, row.facts.linesNeededAfter) }
    if case .tableRow(let index, let r) = leaf.content, isLastOfLeaf, row.row.cellEnds == nil {
      let table = block.leaves.tables[index]
      let isHeader = r == 0 && table.cells.count > 1
      let isAboveCaption = r == table.cells.count - 1 && table.caption != nil
      if isHeader || isAboveCaption { row.facts.isKeptWithNext = true }
    }
  }
}

extension Cover {
  func scaled(_ padding: CGFloat, by scale: CGFloat) -> CGFloat {
    if case .table = kind { padding * scale } else { padding }
  }
}

extension TextCursor {
  var isAtBlockStart: Bool { leaf == 0 && position == nil }
}

extension MarkdownFlow {
  func figure(_ block: Int, in size: ColumnSize) -> SetFigure {
    let column = ColumnSpace(
      x: 0, top: 0, width: size.width, height: .infinity, fullHeight: size.height, isLastInRegion: true)
    let made = ColumnRows(
      FlowReader(self), from: TextCursor(block: block), in: column, limit: block + 1, ownRowFigures: [block],
      isForced: true)
    var bottom = 0.0
    var fit = RowFit.natural
    while let row = made.row(at: made.rows.count, top: CGFloat(bottom)) {
      let facts = row.facts
      let above = made.rows.count == 1 ? facts.paddingAtCut.above : facts.gapBefore
      bottom += above + facts.padding.above + facts.height + facts.padding.below
      fit = fit.worse(row.row.fit)
    }
    return SetFigure(rows: made.rows, size: CGSize(width: size.width, height: CGFloat(bottom)), fit: fit)
  }
}
