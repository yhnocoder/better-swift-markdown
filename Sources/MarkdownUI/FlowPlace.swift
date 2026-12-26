import Foundation
import MarkdownCore

struct FlowPlace: Equatable {
  var block: Int
  var leaf = 0
  var cell = 0
  var character = 0

  func isAtOrAfter(_ cursor: TextCursor) -> Bool {
    if block != cursor.block { return block > cursor.block }
    if leaf != cursor.leaf { return leaf > cursor.leaf }
    guard let position = cursor.position else { return true }
    return character >= position.characters[safe: cell] ?? 0
  }
}

extension MarkdownFlow {
  func block(holding offset: Int) -> Int? {
    count == 0 ? nil : min(count - 1, document.blocks.partitionPoint { $0.range.upperBound < offset })
  }

  func place(of offset: Int) -> FlowPlace? {
    guard let holding = block(holding: offset) else { return nil }
    let offset = min(offset, document.blocks[count - 1].range.upperBound)
    var place = FlowPlace(block: holding)
    let leaves = block(holding).leaves
    place.leaf = Self.nearest(offset, in: leaves.leaves.map { $0.span(in: leaves) })
    let texts = leaves.leaves[place.leaf].texts(in: leaves)
    place.cell = Self.nearest(offset, in: texts.map(\.display.sourceSpan))
    place.character = texts[safe: place.cell]?.display.character(at: offset) ?? 0
    return place
  }

  func shownOffset(near offset: Int) -> Int? {
    guard let place = place(of: offset) else { return nil }
    let leaves = block(place.block).leaves
    guard let text = leaves.leaves[place.leaf].texts(in: leaves)[safe: place.cell], text.holdsCaret else { return nil }
    return text.display.toSource[safe: place.character]
  }

  private static func nearest(_ offset: Int, in spans: [ClosedRange<Int>]) -> Int {
    if let holding = spans.firstIndex(where: { $0.contains(offset) }) { return holding }
    let after = spans.indices.filter { spans[$0].lowerBound > offset }
    return after.min { spans[$0].lowerBound < spans[$1].lowerBound } ?? max(0, spans.count - 1)
  }
}

extension Leaf {
  func texts(in leaves: BlockLeaves) -> [PreparedText] {
    switch content {
    case .text(let text): [text]
    case .codeLine(let line, _): [line.text]
    case .tableRow(let table, let row): leaves.tables[table].cells[row]
    case .diagram, .formula, .rule, .empty: []
    }
  }

  fileprivate func span(in leaves: BlockLeaves) -> ClosedRange<Int> {
    let spans = texts(in: leaves).filter(\.holdsCaret).map(\.display.sourceSpan)
    guard let first = spans.map(\.lowerBound).min(), let last = spans.map(\.upperBound).max() else {
      return source.lowerBound...source.upperBound
    }
    return first...last
  }
}

extension DisplayText {
  var sourceSpan: ClosedRange<Int> {
    let start = startSource ?? toSource.first ?? endSource
    return start...max(start, endSource)
  }

  func character(at offset: Int) -> Int {
    min(sourceEnds.firstIndex { $0 > offset } ?? sourceEnds.count, sourceEnds.count - 1)
  }
}

extension Array {
  func partitionPoint(where isBefore: (Element) -> Bool) -> Int {
    var low = 0
    var high = count
    while low < high {
      let middle = (low + high) / 2
      if isBefore(self[middle]) { low = middle + 1 } else { high = middle }
    }
    return low
  }
}
