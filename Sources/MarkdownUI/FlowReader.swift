import CoreGraphics
import MarkdownCore

final class FlowReader {
  let flow: MarkdownFlow
  private(set) var farthest = 0

  init(_ flow: MarkdownFlow) { self.flow = flow }

  var count: Int { flow.count }
  var options: FlowOptions { flow.options }
  var narrowestLine: CGFloat { flow.narrowestLine }

  @discardableResult
  func reach(_ block: Int) -> Int {
    farthest = max(farthest, block)
    return block
  }

  func rule(of block: Int) -> BlockRule { flow.rules[reach(block)] }

  func placement(of block: Int) -> Placement { flow.placement(of: reach(block)) }

  func hasRoom(beside width: CGFloat, _ spacing: CGFloat, in column: CGFloat) -> Bool {
    flow.hasRoom(beside: width, spacing, in: column)
  }

  func gap(after p: Int, before b: Int) -> CGFloat { flow.gap(after: reach(p), before: reach(b)) }

  func source(of block: Int) -> Range<Int> { flow.document.blocks[reach(block)].range }

  func isHeading(_ block: Int) -> Bool {
    if case .heading = flow.document.blocks[reach(block)].kind { true } else { false }
  }

  func isSpanning(_ block: Int) -> Bool { flow.isSpanning(reach(block)) }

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

  func floats(ahead cursor: TextCursor, spanning: Span, before limit: Int) -> [Int] {
    flow.floats(ahead: cursor, spanning: spanning, before: limit)
  }

  func nextSpanning(from block: Int) -> Int { flow.nextSpanning(from: block) }

  func nextInText(from block: Int) -> Int {
    reach((block..<count).first { flow.placement(of: $0) == .inline } ?? count)
  }

  func turnsPage(at cursor: TextCursor) -> Bool {
    guard cursor.isAtBlockStart else { return false }
    let next = reach((cursor.block..<count).first { !flow.isFloating($0) } ?? count)
    return (cursor.block..<min(count, next + 1)).contains { flow.rules[$0].breakBefore == .region }
  }
}

extension MarkdownFlow {
  func isSpanning(_ block: Int) -> Bool { rules[block].span == .all && placement(of: block) == .inline }

  func isFloating(_ block: Int) -> Bool { maximumLead(of: block) != nil }

  func maximumLead(of block: Int) -> Int? {
    switch placement(of: block) {
    case .top(let lead), .bottom(let lead): lead
    case .inline, .wrap: nil
    }
  }

  fileprivate func nextSpanning(from block: Int) -> Int { (block..<count).first(where: isSpanning) ?? count }

  fileprivate func floats(ahead cursor: TextCursor, spanning: Span, before limit: Int) -> [Int] {
    var out: [Int] = []
    let first = cursor.block
    for block in first..<max(first, min(limit, farthestLead[first] + 1)) {
      let rule = rules[block]
      if block > first, rule.breakBefore == .region || (rule.breakBefore == .column && spanning == .column) { break }
      guard let lead = maximumLead(of: block) else { continue }
      let isPassed = block == first && !cursor.isAtBlockStart
      if !isPassed, textBlocks[block] - textBlocks[first] <= lead, rule.span == spanning { out.append(block) }
    }
    return out
  }

  static func textBlocks(before leads: [Int?]) -> [Int] {
    leads.reduce(into: [0]) { counts, lead in counts.append(counts[counts.count - 1] + (lead == nil ? 1 : 0)) }
  }

  static func farthestLeads(_ leads: [Int?]) -> [Int] {
    var farthest = Array(0...leads.count)
    let textBlocks = textBlocks(before: leads)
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
