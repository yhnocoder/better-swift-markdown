import MarkdownCore

struct BlockSource: Sendable, Hashable, Codable {
  var block: Int
  var range: Range<Int>
}

struct PageRecord: Sendable, Hashable, Codable {
  struct Forced: Sendable, Hashable, Codable {
    var source: BlockSource
    var width: Double
    var height: Double
  }

  struct Relaxed: Sendable, Hashable, Codable {
    var source: BlockSource
    var rule: RelaxedRule.Rule
  }

  var floats: [Int] = []
  var forced: [Forced] = []
  var relaxed: [Relaxed] = []
  var farthest: Int
  var searchedThrough: Int
}

extension MarkdownFlow {
  func blockSource(_ source: Range<Int>) -> BlockSource {
    let block = max(0, document.blocks.partitionPoint { $0.range.lowerBound <= source.lowerBound } - 1)
    let start = document.blocks[block].range.lowerBound
    return BlockSource(block: block, range: (source.lowerBound - start)..<(source.upperBound - start))
  }

  func source(_ source: BlockSource) -> Range<Int> {
    let start = document.blocks[source.block].range.lowerBound
    return (source.range.lowerBound + start)..<(source.range.upperBound + start)
  }
}

struct Pagination: Sendable, Hashable, Codable {
  private(set) var boundaries = [MarkdownPosition.start]
  private(set) var records: [PageRecord] = []
  private(set) var isFinished = false

  var idlePages: Int { boundaries.reversed().prefix { $0 == boundaries.last }.count - 1 }

  mutating func add(_ record: PageRecord, endingAt end: MarkdownPosition, isFinished: Bool) {
    records.append(record)
    boundaries.append(end)
    self.isFinished = isFinished
  }

  mutating func goBack(to page: Int) {
    boundaries.removeSubrange((page + 1)...)
    records.removeSubrange(page...)
    isFinished = false
  }

  func page(holding place: FlowPlace, isFloat: Bool) -> Int? {
    if isFloat, let page = records.firstIndex(where: { $0.floats.contains(place.block) }) { return page }
    let page = boundaries.partitionPoint { place.isAtOrAfter($0.text) } - 1
    guard page < records.count, !(isFloat && boundaries[page + 1].pending.contains(place.block)) else { return nil }
    return page
  }
}
