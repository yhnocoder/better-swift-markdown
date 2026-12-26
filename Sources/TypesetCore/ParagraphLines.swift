import Foundation

public struct LineSegment: Sendable, Equatable {
  public enum Break: Sendable, Equatable {
    case betweenWords
    case hyphen
    case insideWord
  }

  public var width: Double
  public var widthAtLineEnd: Double
  public var gaps: Int
  public var gapsAtLineEnd: Int
  public var breakAfter: Break
  public var size: LineSize

  public init(
    width: Double, widthAtLineEnd: Double, gaps: Int = 0, gapsAtLineEnd: Int = 0, breakAfter: Break = .betweenWords,
    size: LineSize = LineSize()
  ) {
    self.width = width
    self.widthAtLineEnd = widthAtLineEnd
    self.gaps = gaps
    self.gapsAtLineEnd = gapsAtLineEnd
    self.breakAfter = breakAfter
    self.size = size
  }
}

public struct LineSize: Sendable, Equatable {
  public var above: Double
  public var below: Double
  public var narrowest: Double
  public var height: Double { above + below }

  public init(above: Double = 0, below: Double = 0, narrowest: Double = 0) {
    self.above = above
    self.below = below
    self.narrowest = narrowest
  }

  public func union(_ other: LineSize) -> LineSize {
    LineSize(
      above: max(above, other.above), below: max(below, other.below), narrowest: max(narrowest, other.narrowest))
  }
}

public struct LineRoom: Sendable, Equatable {
  public var top: Double
  public var width: Double

  public init(top: Double, width: Double) {
    self.top = top
    self.width = width
  }
}

public struct LineRooms {
  public var clearBelow: Double
  public var room: (_ line: Int, _ top: Double, _ size: LineSize) -> LineRoom

  public init(clearBelow: Double, room: @escaping (_ line: Int, _ top: Double, _ size: LineSize) -> LineRoom) {
    self.clearBelow = clearBelow
    self.room = room
  }
}

public struct LineMeasure: Sendable, Equatable {
  public var width: Double
  public var gaps: Int

  public init(width: Double, gaps: Int) {
    self.width = width
    self.gaps = gaps
  }
}

public enum LineFitness: Int, Sendable, Equatable, Codable {
  case normal, loose, veryLoose
}

public struct LineEnding: Sendable, Hashable, Codable {
  public var fitness: LineFitness
  public var isHyphenated: Bool

  public init(fitness: LineFitness, isHyphenated: Bool = false) {
    self.fitness = fitness
    self.isHyphenated = isHyphenated
  }
}

public enum LineGoal: Sendable, Equatable {
  case fullLines
  case evenSpacing(gapStretch: Double, looseLineLimit: Double, fillsLastLine: Bool)
  case evenWidths
}

public struct ParagraphLines: Sendable {
  public struct Line: Sendable, Equatable {
    public var segments: Range<Int>
    public var ending: LineEnding
  }

  public let lines: [Line]

  public init(
    _ segments: [LineSegment], goal: LineGoal, after previousLine: LineEnding? = nil,
    measuredBy measureLine: ((Range<Int>) -> LineMeasure)? = nil, rooms: LineRooms? = nil,
    lineWidth: (Int) -> Double
  ) {
    let measure = SegmentMeasure(segments, measureLine)
    let evenness: LineSearch.Evenness
    switch goal {
    case .fullLines:
      lines = Self.fullLines(measure, rooms, lineWidth: lineWidth)
      return
    case .evenWidths: evenness = .widths
    case .evenSpacing(let gapStretch, let looseLineLimit, let fillsLastLine):
      evenness = .spacing(gapStretch: gapStretch, looseLineLimit: looseLineLimit, fillsLastLine: fillsLastLine)
    }
    var search = LineSearch(measure, evenness, after: previousLine, rooms: rooms, lineWidth: lineWidth)
    lines = search.bestLines()
  }

  private static func fullLines(_ measure: SegmentMeasure, _ rooms: LineRooms?, lineWidth: (Int) -> Double) -> [Line] {
    var lines: [Line] = []
    var start = 0
    var bottom = 0.0
    while start < measure.count {
      let line = lines.count
      let widthWithoutRooms = lineWidth(line)
      let fits = { (r: Range<Int>) in
        let width = rooms.map { $0.room(line, bottom, measure.size(r)).width } ?? widthWithoutRooms
        return measure.line(r).width <= width + SegmentMeasure.tolerance
      }
      var end = start + 1
      var lastBetweenWords: Int?
      var next = start + 1
      while next <= measure.count, fits(start..<next) {
        end = next
        if next == measure.count || measure.segments[next - 1].breakAfter != .insideWord { lastBetweenWords = next }
        next += 1
      }
      end = lastBetweenWords ?? end
      let isHyphenated = end < measure.count && measure.segments[end - 1].breakAfter == .hyphen
      if let rooms {
        let size = measure.size(start..<end)
        bottom = rooms.room(lines.count, bottom, size).top + size.height
      }
      lines.append(Line(segments: start..<end, ending: LineEnding(fitness: .normal, isHyphenated: isHyphenated)))
      start = end
    }
    return lines
  }
}

private struct SegmentMeasure {
  static let tolerance = 1e-6
  let segments: [LineSegment]
  private var widthBefore: [Double] = [0]
  private var gapsBefore: [Int] = [0]
  private let measureLine: ((Range<Int>) -> LineMeasure)?

  init(_ segments: [LineSegment], _ measureLine: ((Range<Int>) -> LineMeasure)?) {
    self.segments = segments
    self.measureLine = measureLine
    for s in segments {
      widthBefore.append(widthBefore[widthBefore.count - 1] + s.width)
      gapsBefore.append(gapsBefore[gapsBefore.count - 1] + s.gaps)
    }
  }

  var count: Int { segments.count }

  func size(_ r: Range<Int>) -> LineSize { segments[r].reduce(LineSize()) { $0.union($1.size) } }

  func line(_ r: Range<Int>) -> LineMeasure {
    if let measureLine { return measureLine(r) }
    let (start, last) = (r.lowerBound, r.upperBound - 1)
    return LineMeasure(
      width: widthBefore[last] - widthBefore[start] + segments[last].widthAtLineEnd,
      gaps: gapsBefore[last] - gapsBefore[start] + segments[last].gapsAtLineEnd)
  }
}

private struct LineSearch {
  enum Evenness {
    case widths
    case spacing(gapStretch: Double, looseLineLimit: Double, fillsLastLine: Bool)
  }

  private struct Cost {
    var breaksInsideWords = 0
    var linesOfEvenWidth = 0
    var demerits = 0.0

    static func < (a: Cost, b: Cost) -> Bool {
      (a.breaksInsideWords, a.linesOfEvenWidth, a.demerits)
        < (b.breaksInsideWords, b.linesOfEvenWidth, b.demerits)
    }
  }

  private struct Node {
    var end: Int
    var nextLine: Int
    var ending: LineEnding?
    var cost: Cost
    var previous: Int?
    var bottom = 0.0
  }

  private struct Outlook: Hashable {
    let nextLine: Int
    let ending: LineEnding?
    let bottom: Int?
  }

  private static let stepsPerPoint = 1_000.0
  private static let lineDemerits = 10.0
  private static let greatestBadness = 1_000.0
  private static let tooLooseDemerits = 100_000_000.0
  private static let hyphenDemerits = 2_500.0
  private static let consecutiveHyphenDemerits = 10_000.0
  private static let unevenNeighbourDemerits = 10_000.0

  private let measure: SegmentMeasure
  private let evenness: Evenness
  private let lineWidths: [Double]
  private let firstLineOfLastingWidth: Int
  private let widestLine: Double
  private let rooms: LineRooms?
  private var nodes: [Node]
  private var nodesEnding: [[Int]]

  init(
    _ measure: SegmentMeasure, _ evenness: Evenness, after previousLine: LineEnding?, rooms: LineRooms?,
    lineWidth: (Int) -> Double
  ) {
    self.rooms = rooms
    self.measure = measure
    self.evenness = evenness
    let lineWidths = (0..<measure.count).map(lineWidth)
    self.lineWidths = lineWidths
    firstLineOfLastingWidth = lineWidths.lastIndex { $0 != lineWidths.last }.map { $0 + 1 } ?? 0
    widestLine = lineWidths.max() ?? 0
    nodes = [Node(end: 0, nextLine: 0, ending: previousLine, cost: Cost(), previous: nil)]
    nodesEnding = [[0]] + Array(repeating: [], count: measure.count)
  }

  mutating func bestLines() -> [ParagraphLines.Line] {
    guard measure.count > 0 else { return [] }
    for end in 1...measure.count { addNodes(ending: end) }
    var lines: [ParagraphLines.Line] = []
    var at = nodesEnding[measure.count].min { nodes[$0].cost < nodes[$1].cost }
    while let i = at, let previous = nodes[i].previous, let ending = nodes[i].ending {
      lines.append(.init(segments: nodes[previous].end..<nodes[i].end, ending: ending))
      at = previous
    }
    return lines.reversed()
  }

  private mutating func addNodes(ending end: Int) {
    var best: [Outlook: Node] = [:]
    var size = LineSize()
    for start in stride(from: end - 1, through: 0, by: -1) {
      let natural = measure.line(start..<end)
      let isOneSegment = start == end - 1
      if rooms != nil { size = size.union(measure.segments[start].size) }
      guard isOneSegment || natural.width <= widestLine + SegmentMeasure.tolerance else { break }
      for i in nodesEnding[start] {
        let room = rooms?.room(nodes[i].nextLine, nodes[i].bottom, size)
        let width = room?.width ?? lineWidths[nodes[i].nextLine]
        guard isOneSegment || natural.width <= width + SegmentMeasure.tolerance else { continue }
        var node = line(start..<end, after: i, natural: natural, width: width)
        if let room { node.bottom = room.top + size.height }
        let outlook = Outlook(nextLine: node.nextLine, ending: node.ending, bottom: steps(to: node.bottom))
        if let other = best[outlook], !(node.cost < other.cost) { continue }
        best[outlook] = node
      }
    }
    nodesEnding[end] = Array(nodes.count..<nodes.count + best.count)
    nodes += best.values.sorted { ($0.previous ?? 0) < ($1.previous ?? 0) }
  }

  private func steps(to bottom: Double) -> Int? {
    guard let rooms, bottom < rooms.clearBelow else { return nil }
    return Int((bottom * Self.stepsPerPoint).rounded())
  }

  private func line(_ r: Range<Int>, after previous: Int, natural: LineMeasure, width: Double) -> Node {
    let before = nodes[previous]
    let isLast = r.upperBound == measure.count
    let slack = max(0, width - natural.width)
    var cost = before.cost
    var fitness = LineFitness.normal
    if !isLast, measure.segments[r.upperBound - 1].breakAfter == .insideWord { cost.breaksInsideWords += 1 }
    switch evenness {
    case .widths:
      cost.linesOfEvenWidth += 1
      cost.demerits += slack * slack
    case .spacing(let gapStretch, let looseLineLimit, let fillsLastLine):
      var badness = 0.0
      if !isLast || fillsLastLine, slack > SegmentMeasure.tolerance {
        let ratio = natural.gaps > 0 ? slack / (Double(natural.gaps) * gapStretch) : .infinity
        badness = min(Self.greatestBadness, 100 * ratio * ratio * ratio)
        fitness = ratio <= 0.5 ? .normal : ratio <= 1 ? .loose : .veryLoose
        if natural.gaps == 0 || slack > looseLineLimit * width {
          cost.demerits += Self.tooLooseDemerits * (slack / width) * (slack / width)
        }
      }
      cost.demerits += (Self.lineDemerits + badness) * (Self.lineDemerits + badness)
      if let last = before.ending?.fitness, abs(last.rawValue - fitness.rawValue) > 1 {
        cost.demerits += Self.unevenNeighbourDemerits
      }
    }
    let isHyphenated = !isLast && measure.segments[r.upperBound - 1].breakAfter == .hyphen
    if isHyphenated {
      cost.demerits += Self.hyphenDemerits
      if before.ending?.isHyphenated == true { cost.demerits += Self.consecutiveHyphenDemerits }
    }
    return Node(
      end: r.upperBound, nextLine: min(before.nextLine + 1, firstLineOfLastingWidth),
      ending: LineEnding(fitness: fitness, isHyphenated: isHyphenated), cost: cost, previous: previous)
  }
}
