import CoreGraphics
import CoreText

struct GlyphEdges {
  private let indices: [Int]
  private let edges: [CGFloat]

  init(_ line: CTLine, characters: ArraySlice<SpacedText.Character>, cutsBefore: [Int: CGFloat]) {
    var positions: [Int: CGFloat] = [:]
    for run in CTLineGetGlyphRuns(line) as! [CTRun] {
      let n = CTRunGetGlyphCount(run)
      var at = [CGPoint](repeating: .zero, count: n)
      var strings = [CFIndex](repeating: 0, count: n)
      CTRunGetPositions(run, CFRange(), &at)
      CTRunGetStringIndices(run, CFRange(), &strings)
      for (index, position) in zip(strings, at) {
        positions[index] = min(position.x, positions[index] ?? .infinity)
      }
    }
    let end = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    var indices = [characters.last.map { $0.range.location + $0.range.length } ?? 0]
    var edges = [end]
    for i in characters.indices.reversed() {
      let start = characters[i].range.location
      let isFirst = i == characters.startIndex
      let position = positions[start].map { $0 + (isFirst ? 0 : cutsBefore[i] ?? 0) }
      indices.append(start)
      edges.append(position ?? edges[edges.count - 1])
    }
    self.indices = indices.reversed()
    self.edges = edges.reversed()
  }

  func x(at index: Int) -> CGFloat {
    let next = indices.partitioningIndex { $0 > index }
    return edges[max(0, next - 1)]
  }

  func index(at x: CGFloat) -> Int {
    let next = edges.partitioningIndex { $0 >= x }
    guard next > 0 else { return indices[0] }
    guard next < edges.count else { return indices[indices.count - 1] }
    return x - edges[next - 1] < edges[next] - x ? indices[next - 1] : indices[next]
  }
}

extension Array {
  func partitioningIndex(where isInSecondPart: (Element) -> Bool) -> Int {
    var low = 0
    var high = count
    while low < high {
      let middle = (low + high) / 2
      if isInSecondPart(self[middle]) { high = middle } else { low = middle + 1 }
    }
    return low
  }
}
