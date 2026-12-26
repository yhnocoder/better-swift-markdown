import CoreGraphics
import MarkdownCore

final class FlowReader {
  let flow: MarkdownFlow
  private(set) var farthest = 0
  private var place: (region: MarkdownRegion, following: MarkdownRegion, start: MarkdownPosition)?
  private var tablesInText: [Int: Bool] = [:]

  init(_ flow: MarkdownFlow) { self.flow = flow }

  var count: Int { flow.count }
  var options: FlowOptions { flow.options }
  var narrowestLine: CGFloat { flow.narrowestLine }

  @discardableResult
  func reach(_ block: Int) -> Int {
    farthest = max(farthest, block)
    return block
  }

  func enter(_ region: MarkdownRegion, following: MarkdownRegion, from start: MarkdownPosition) {
    place = (region, following, start)
    tablesInText = [:]
  }

  func rule(of block: Int) -> BlockRule { flow.rules[reach(block)] }

  func placement(of block: Int) -> Placement { placementHere(of: reach(block)) }

  private func placementHere(of block: Int) -> Placement {
    let placement = flow.placement(of: block)
    return placement != .inline && flow.isTable(block) && staysInText(block) ? .inline : placement
  }

  private func staysInText(_ table: Int) -> Bool {
    guard let start = place?.start, !start.pending.contains(table), !start.placedAhead.contains(table) else {
      return false
    }
    if start.text.block == table, !start.text.isAtBlockStart { return true }
    if let known = tablesInText[table] { return known }
    let stays = !canEverFit(table)
    tablesInText[table] = stays
    return stays
  }

  func canEverFit(_ block: Int) -> Bool {
    guard let place else { return true }
    let columns = [place.region, place.following].flatMap {
      flow.rules[block].span == .all ? [$0.fullWidthSpace] : $0.columnSpaces
    }
    return columns.contains { column in
      let figure = flow.figure(block, in: column.size)
      return figure.fit.rank < 2 && column.holds(height: figure.size.height)
    }
  }

  func hasRoom(beside width: CGFloat, _ spacing: CGFloat, in column: CGFloat) -> Bool {
    flow.hasRoom(beside: width, spacing, in: column)
  }

  func gap(after p: Int, before b: Int) -> CGFloat { flow.gap(after: reach(p), before: reach(b)) }

  func source(of block: Int) -> Range<Int> { flow.document.blocks[reach(block)].range }

  func isHeading(_ block: Int) -> Bool {
    if case .heading = flow.document.blocks[reach(block)].kind { true } else { false }
  }

  func isSpanning(_ block: Int) -> Bool { rule(of: block).span == .all && placement(of: block) == .inline }

  func isOver(at block: Int, limit: Int?) -> Bool {
    if let limit { return block >= limit }
    return block >= count || (flow.rules[block].span == .all && placementHere(of: block) == .inline)
  }

  func block(_ block: Int) -> FlowBlock { flow.block(reach(block)) }

  func table(_ index: Int, of block: Int, in width: CGFloat) -> (PreparedTable, SetTable) {
    flow.table(index, of: reach(block), in: width)
  }

  func setter(for block: Int, in column: ColumnSize) -> RowSetter { flow.setter(for: reach(block), in: column) }

  func rows(
    of leaf: Int, in block: Int, from start: LeafPosition?, column: ColumnSize, rooms: TextRooms? = nil
  ) -> LeafRows {
    flow.rows(of: leaf, in: reach(block), from: start, column: column, rooms: rooms)
  }

  func figure(_ block: Int, in size: ColumnSize) -> SetFigure { flow.figure(reach(block), in: size) }

  func floats(ahead cursor: TextCursor, spanning: Span, before limit: Int?) -> [Int] {
    var out: [Int] = []
    var textBlocks = 0
    let first = cursor.block
    for block in first..<max(first, min(count, flow.farthestLead[first] + 1)) {
      if isOver(at: block, limit: limit) { break }
      let rule = flow.rules[block]
      if block > first, rule.breakBefore == .region || (rule.breakBefore == .column && spanning == .column) { break }
      guard let lead = placementHere(of: block).maximumLead else {
        textBlocks += 1
        continue
      }
      let isPassed = block == first && !cursor.isAtBlockStart
      if !isPassed, textBlocks <= lead, rule.span == spanning { out.append(block) }
    }
    return out
  }

  func nextInText(from block: Int) -> Int {
    reach((block..<count).first { placementHere(of: $0) == .inline } ?? count)
  }

  func turnsPage(at cursor: TextCursor) -> Bool {
    guard cursor.isAtBlockStart else { return false }
    let next = reach((cursor.block..<count).first { placementHere(of: $0).maximumLead == nil } ?? count)
    return (cursor.block..<min(count, next + 1)).contains { flow.rules[$0].breakBefore == .region }
  }
}

extension Placement {
  var maximumLead: Int? {
    switch self {
    case .top(let lead), .bottom(let lead): lead
    case .inline, .wrap: nil
    }
  }
}

extension MarkdownRegion {
  func space(_ column: Column, top: CGFloat, height: CGFloat, isLast: Bool) -> ColumnSpace {
    ColumnSpace(
      x: column.x, top: top, width: column.width, height: height, fullHeight: self.height, isLastInRegion: isLast,
      obstacles: exclusions.map { $0.offsetBy(dx: -column.x, dy: -top) }
        .filter { $0.maxY > 0 && $0.maxX > 0 && $0.minX < column.width })
  }

  var columnSpaces: [ColumnSpace] {
    columns.enumerated().map { i, column in space(column, top: 0, height: height, isLast: i == columns.count - 1) }
  }

  var fullWidthSpace: ColumnSpace { space(fullWidthColumn, top: 0, height: height, isLast: true) }
}

extension MarkdownFlow {
  static func farthestLeads(_ leads: [Int?]) -> [Int] {
    var farthest = Array(0...leads.count)
    let textBlocks = leads.reduce(into: [0]) { counts, lead in
      counts.append(counts[counts.count - 1] + (lead == nil ? 1 : 0))
    }
    for (block, lead) in leads.enumerated() {
      guard let lead else { continue }
      let earliest = textBlocks[block] - min(max(0, lead), textBlocks[block])
      let first = textBlocks.partitionPoint { $0 < earliest }
      farthest[first] = max(farthest[first], block)
    }
    for block in farthest.indices.dropFirst() { farthest[block] = max(farthest[block], farthest[block - 1]) }
    return farthest
  }
}
