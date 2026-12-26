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

struct PageStart: Sendable, Hashable, Codable {
  var index = 0
  var position = MarkdownPosition.start
  var blankPages = 0
  var idleRegions = 0
}

struct Pagination: Sendable, Hashable, Codable {
  private(set) var boundaries = [MarkdownPosition.start]
  private(set) var records: [PageRecord] = []
  private(set) var next: PageStart? = PageStart()

  var isFinished: Bool { next == nil }

  mutating func add(_ record: PageRecord, endingAt end: PageStart, isFinished: Bool) {
    records.append(record)
    boundaries.append(end.position)
    next = isFinished ? nil : end
  }

  mutating func goBack(to page: Int) {
    boundaries.removeSubrange((page + 1)...)
    records.removeSubrange(page...)
    next = PageStart(index: page, position: boundaries[page])
  }

  func page(holding place: FlowPlace, isFloat: Bool) -> Int? {
    if isFloat { return records.firstIndex { $0.floats.contains(place.block) } }
    let started = boundaries.partitionPoint { place.isAtOrAfter($0.text) }
    return started - 1 < records.count ? started - 1 : nil
  }
}
