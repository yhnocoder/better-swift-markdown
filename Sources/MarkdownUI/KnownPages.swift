import MarkdownCore

struct KnownPage: Sendable {
  var index: Int
  var start: MarkdownPosition
  var end: MarkdownPosition
  var record: PageRecord
  var isFinished: Bool

  func moved(by moves: BlockMoves) -> KnownPage? {
    let seen = start.text.block...moves.old.farthestLead[record.farthest]
    guard moves.keepTogether(seen), let farthest = moves[record.farthest], let last = moves[seen.upperBound],
      moves.new.farthestLead[farthest] <= last,
      let start = start.moved(by: moves), let end = end.moved(by: moves), let record = record.moved(by: moves)
    else { return nil }
    return KnownPage(index: index, start: start, end: end, record: record, isFinished: isFinished)
  }
}

struct BlockMoves {
  let old: MarkdownFlow
  let new: MarkdownFlow
  private let places: [Int?]

  init(from old: MarkdownFlow, to new: MarkdownFlow) {
    self.old = old
    self.new = new
    let placeOfID = Dictionary(uniqueKeysWithValues: zip(new.ids, new.ids.indices))
    places = old.ids.map { placeOfID[$0] } + [new.count]
  }

  subscript(block: Int) -> Int? { places[block] }

  func all(_ blocks: [Int]) -> [Int]? {
    let moved = blocks.compactMap { places[$0] }
    return moved.count == blocks.count ? moved : nil
  }

  func keepTogether(_ blocks: ClosedRange<Int>) -> Bool {
    guard let first = places[blocks.lowerBound] else { return false }
    return blocks.allSatisfy { places[$0] == first + $0 - blocks.lowerBound }
  }
}

extension TextCursor {
  func isBefore(_ other: TextCursor) -> Bool {
    let progress = { (cursor: TextCursor) in cursor.position?.characters.reduce(0, +) ?? 0 }
    return (block, leaf, progress(self)) < (other.block, other.leaf, progress(other))
  }
}

extension MarkdownPosition {
  func moved(by moves: BlockMoves) -> MarkdownPosition? {
    guard let block = moves[text.block], let pending = moves.all(pending), let placedAhead = moves.all(placedAhead)
    else { return nil }
    var out = self
    out.text.block = block
    out.pending = pending
    out.placedAhead = placedAhead
    return out
  }
}

extension PageRecord {
  func moved(by moves: BlockMoves) -> PageRecord? {
    guard let floats = moves.all(floats), let farthest = moves[farthest],
      let forcedBlocks = moves.all(forced.map(\.source.block)),
      let relaxedBlocks = moves.all(relaxed.map(\.source.block))
    else { return nil }
    var out = self
    out.floats = floats
    out.farthest = farthest
    for (i, block) in forcedBlocks.enumerated() { out.forced[i].source.block = block }
    for (i, block) in relaxedBlocks.enumerated() { out.relaxed[i].source.block = block }
    return out
  }
}
