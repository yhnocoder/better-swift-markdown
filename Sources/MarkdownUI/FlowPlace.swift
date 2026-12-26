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
  func place(of offset: Int) -> FlowPlace? {
    let blocks = document.blocks
    guard !blocks.isEmpty else { return nil }
    let ending = blocks.partitionPoint { $0.range.upperBound < offset }
    guard ending < blocks.count else { return place(of: blocks[count - 1].range.upperBound) }
    var place = FlowPlace(block: ending)
    let leaves = block(ending).leaves
    place.leaf = Self.nearest(offset, in: leaves.leaves.map { $0.span(in: leaves) })
    switch leaves.leaves[place.leaf].content {
    case .text(let text):
      place.character = text.display.character(at: offset)
    case .codeLine(let line, _):
      place.character = line.text.display.character(at: offset)
    case .tableRow(let table, let row):
      let cells = leaves.tables[table].cells[row]
      place.cell = Self.nearest(offset, in: cells.map(\.display.sourceSpan))
      place.character = cells[safe: place.cell]?.display.character(at: offset) ?? 0
    case .diagram, .formula, .rule, .empty: break
    }
    return place
  }

  private static func nearest(_ offset: Int, in spans: [ClosedRange<Int>]) -> Int {
    if let holding = spans.firstIndex(where: { $0.contains(offset) }) { return holding }
    let after = spans.indices.filter { spans[$0].lowerBound > offset }
    return after.min { spans[$0].lowerBound < spans[$1].lowerBound } ?? max(0, spans.count - 1)
  }
}

extension Leaf {
  fileprivate func span(in leaves: BlockLeaves) -> ClosedRange<Int> {
    switch content {
    case .text(let text): text.display.sourceSpan
    case .codeLine(let line, _): line.text.display.sourceSpan
    case .tableRow(let table, let row):
      leaves.tables[table].cells[row].map(\.display.sourceSpan).reduce(nil) { (whole: ClosedRange<Int>?, cell) in
        whole.map { min($0.lowerBound, cell.lowerBound)...max($0.upperBound, cell.upperBound) } ?? cell
      } ?? source.lowerBound...source.upperBound
    case .diagram, .formula, .rule, .empty: source.lowerBound...source.upperBound
    }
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
