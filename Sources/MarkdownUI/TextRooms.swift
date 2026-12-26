import CoreGraphics
import TypesetCore

struct TextRoom: Equatable {
  var top: CGFloat
  var left: CGFloat
  var width: CGFloat
}

extension [CGRect] {
  func clearTop(from top: CGFloat, for size: CGSize, x: CGFloat) -> CGFloat {
    let above = filter { $0.minX < x + size.width && $0.maxX > x }.sorted { $0.minY < $1.minY }
    return above.reduce(top) { y, obstacle in obstacle.minY < y + size.height ? Swift.max(y, obstacle.maxY) : y }
  }
}

struct TextRooms {
  private static let tolerance: CGFloat = 1e-6
  let obstacles: [CGRect]
  let width: CGFloat
  let insets: CGFloat
  let narrowestLine: CGFloat

  init?(obstacles: [CGRect], width: CGFloat, insets: CGFloat = 0, narrowestLine: CGFloat) {
    let inTheWay = obstacles.filter { $0.maxY > 0 && $0.maxX > 0 && $0.minX < width && !$0.isEmpty }
    guard !inTheWay.isEmpty else { return nil }
    self.obstacles = inTheWay
    self.width = width
    self.insets = insets
    self.narrowestLine = min(narrowestLine, width - insets)
  }

  var clearBelow: CGFloat { obstacles.reduce(0) { max($0, $1.maxY) } }

  func room(from top: CGFloat, height: CGFloat, atLeast needed: CGFloat = 0) -> TextRoom {
    let needed = min(max(narrowestLine, needed) + insets, width) - Self.tolerance
    var top = top
    while true {
      let beside = obstacles.filter { $0.minY < top + height - Self.tolerance && $0.maxY > top + Self.tolerance }
      guard let nextTop = beside.map(\.maxY).min() else { return TextRoom(top: top, left: 0, width: width - insets) }
      let blank = widestBlank(beside: beside)
      if blank.width >= needed { return TextRoom(top: top, left: blank.left, width: blank.width - insets) }
      top = nextTop
    }
  }

  private func widestBlank(beside obstacles: [CGRect]) -> (left: CGFloat, width: CGFloat) {
    var widest: (left: CGFloat, width: CGFloat) = (0, 0)
    var left: CGFloat = 0
    for (from, to) in obstacles.map({ ($0.minX, $0.maxX) }).sorted(by: { $0.0 < $1.0 }) + [(width, width)] {
      if min(from, width) - left > widest.width { widest = (left, min(from, width) - left) }
      left = max(left, to)
    }
    return widest
  }
}
