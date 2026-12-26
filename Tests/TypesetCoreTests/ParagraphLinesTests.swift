import Testing
import TypesetCore

struct ParagraphLinesTests {
  private let spacing = LineGoal.evenSpacing(gapStretch: 2, looseLineLimit: 0.16, fillsLastLine: false)

  private func words(_ widths: [Double], space: Double = 3) -> [LineSegment] {
    widths.map { LineSegment(width: $0 + space, widthAtLineEnd: $0, gaps: 1) }
  }

  private func ends(
    _ segments: [LineSegment], _ goal: LineGoal, after previousLine: LineEnding? = nil, width: (Int) -> Double
  ) -> [Int] {
    ParagraphLines(segments, goal: goal, after: previousLine, lineWidth: width).lines
      .map(\.segments.upperBound)
  }

  private func naturalWidth(_ segments: ArraySlice<LineSegment>) -> Double {
    segments.dropLast().reduce(0) { $0 + $1.width } + (segments.last?.widthAtLineEnd ?? 0)
  }

  private func everyWayToBreak(_ count: Int) -> [[Int]] {
    (0..<(1 << (count - 1))).map { mask in (1..<count).filter { mask & (1 << ($0 - 1)) != 0 } + [count] }
  }

  @Test(arguments: [
    LineGoal.fullLines, .evenWidths, .evenSpacing(gapStretch: 2, looseLineLimit: 0.16, fillsLastLine: true),
  ])
  func aParagraphThatFitsIsOneLine(_ goal: LineGoal) {
    #expect(ends(words([10, 10, 10]), goal) { _ in 100 } == [3])
    #expect(ends([], goal) { _ in 100 } == [])
  }

  @Test func fullLinesTakeAsManySegmentsAsFit() {
    #expect(ends(words([40, 40, 14, 40, 40]), .fullLines) { _ in 100 } == [3, 5])
  }

  @Test func spaceAfterALinesLastWordDoesNotCount() {
    #expect(ends(words([48, 49, 10]), .fullLines) { _ in 100 } == [2, 3])
    #expect(ends(words([48, 49, 10]), spacing) { _ in 100 } == [2, 3])
  }

  @Test func fullLinesBreakInsideAWordOnlyWhenNothingElseFits() {
    var segments = words([60]) + words([40, 40, 40], space: 0)
    segments[1].breakAfter = .insideWord
    segments[2].breakAfter = .insideWord
    #expect(ends(segments, .fullLines) { _ in 100 } == [1, 3, 4])
  }

  private func besideFigure(_ height: Double, narrowTo narrow: Double) -> LineRooms {
    LineRooms(clearBelow: height) { _, top, size in
      guard top < height else { return LineRoom(top: top, width: 100) }
      return size.narrowest <= narrow ? LineRoom(top: top, width: narrow) : LineRoom(top: height, width: 100)
    }
  }

  @Test func linesBesideAFigureAreAsNarrowAsTheirHeightSays() {
    var random = SeededRandom()
    for _ in 0..<100 {
      let segments = words(
        (0..<Int.random(in: 1...40, using: &random)).map { _ in .random(in: 2...50, using: &random) }
      )
      .map {
        var segment = $0
        segment.size = LineSize(above: 8, below: 2)
        return segment
      }
      for goal in [.fullLines, .evenWidths, spacing] {
        let byHeight = ParagraphLines(segments, goal: goal, rooms: besideFigure(25, narrowTo: 60)) { _ in 100 }.lines
        let byNumber = ParagraphLines(segments, goal: goal) { $0 < 3 ? 60 : 100 }.lines
        #expect(byHeight == byNumber)
      }
    }
  }

  @Test(arguments: [LineGoal.fullLines, .evenWidths]) func aTallerLineLeavesFewerNarrowLines(_ goal: LineGoal) {
    var segments = words(Array(repeating: 45, count: 6))
    for i in segments.indices { segments[i].size = LineSize(above: 8, below: 2) }
    segments[0].size = LineSize(above: 20, below: 2)
    let lines = ParagraphLines(segments, goal: goal, rooms: besideFigure(25, narrowTo: 60)) { _ in 100 }.lines
    #expect(lines.map(\.segments.count) == [1, 1, 2, 2])
    let below = segments.map { segment in
      var wide = segment
      wide.size.narrowest = 80
      return wide
    }
    #expect(ParagraphLines(below, goal: goal, rooms: besideFigure(25, narrowTo: 60)) { _ in 100 }.lines.count == 3)
  }

  @Test func everyLineFitsAndEverySegmentIsSetOnce() {
    var random = SeededRandom()
    for _ in 0..<200 {
      let segments = words(
        (0..<Int.random(in: 1...40, using: &random)).map { _ in .random(in: 2...60, using: &random) })
      for goal in [.fullLines, .evenWidths, spacing] {
        let lines = ParagraphLines(segments, goal: goal) { $0 == 0 ? 80 : 100 }.lines
        #expect(lines.flatMap { Array($0.segments) } == Array(segments.indices))
        for (i, line) in lines.enumerated() {
          #expect(naturalWidth(segments[line.segments]) <= (i == 0 ? 80 : 100) + 1e-6)
        }
      }
    }
  }

  @Test(arguments: [[100], [70, 100], [100, 80, 100], [60, 100, 100, 90, 100]] as [[Double]])
  func evenWidthsAreTheMostEvenOfTheFewestLines(_ lineWidths: [Double]) {
    let width = { (line: Int) in lineWidths[min(line, lineWidths.count - 1)] }
    var random = SeededRandom()
    for _ in 0..<60 {
      let segments = words((0..<9).map { _ in .random(in: 10...50, using: &random) })
      let unevenness = { (ends: [Int]) -> (Int, Double)? in
        let widths = zip([0] + ends, ends).map { naturalWidth(segments[$0..<$1]) }
        let slacks = widths.enumerated().map { width($0.offset) - $0.element }
        guard slacks.allSatisfy({ $0 >= 0 }) else { return nil }
        return (ends.count, slacks.reduce(0) { $0 + $1 * $1 })
      }
      let best = everyWayToBreak(9).compactMap(unevenness).min { $0 < $1 }!
      let found = unevenness(ends(segments, .evenWidths, width: width))!
      #expect(found.0 == best.0 && abs(found.1 - best.1) < 1e-6)
    }
  }

  @Test func evenSpacingAvoidsALooseLineThatFullLinesLeave() {
    let segments = words([30, 30, 20, 60, 34, 60, 30])
    let loosest = { (ends: [Int]) in
      zip([0] + ends, ends).dropLast().map { 100 - naturalWidth(segments[$0..<$1]) }.max()!
    }
    let full = ends(segments, .fullLines) { _ in 100 }
    let even = ends(segments, spacing) { _ in 100 }
    #expect(loosest(even) <= loosest(full))
  }

  @Test func aTooLooseLineIsTakenBeforeABreakInsideAWord() {
    var segments = words([50]) + words([45, 45], space: 0) + words([20])
    segments[1].breakAfter = .insideWord
    #expect(ends(segments, spacing) { _ in 100 } == [1, 3, 4])
  }

  @Test func severalSlightlyLooseLinesAreBetterThanOneNearlyEmptyLine() {
    let segments = words([40, 32, 15, 60, 45, 30, 70, 20])
    let lines = ParagraphLines(segments, goal: spacing) { _ in 100 }.lines
    #expect(lines.dropLast().allSatisfy { naturalWidth(segments[$0.segments]) > 50 })
  }

  @Test func aSegmentWiderThanTheLineHasALineOfItsOwn() {
    for goal in [.fullLines, .evenWidths, spacing] {
      #expect(ends(words([20, 150, 20]), goal) { _ in 100 } == [1, 2, 3])
    }
  }

  @Test func hyphensAreUsedOnlyWhereTheyHelp() {
    var helpful = words([40, 25, 30, 90, 20])
    helpful[1] = LineSegment(width: 25, widthAtLineEnd: 30, breakAfter: .hyphen)
    #expect(ends(helpful, spacing) { _ in 100 }.first != 2)
    var needed = words([60, 37, 60, 90, 20])
    needed[1] = LineSegment(width: 32, widthAtLineEnd: 37, breakAfter: .hyphen)
    #expect(ends(needed, spacing) { _ in 100 }.first == 2)
  }

  @Test(arguments: [LineGoal.evenWidths, .evenSpacing(gapStretch: 2, looseLineLimit: 0.16, fillsLastLine: false)])
  func aLongParagraphIsBrokenInGoodTime(_ goal: LineGoal) {
    var random = SeededRandom()
    let segments = words((0..<4000).map { _ in .random(in: 5...40, using: &random) })
    let time = ContinuousClock().measure { _ = ParagraphLines(segments, goal: goal) { $0 == 0 ? 280 : 300 } }
    #expect(time < .seconds(10))
  }

  @Test func aSecondHyphenInARowIsAvoidedAcrossTheStartToo() {
    let hyphen = LineSegment(width: 1, widthAtLineEnd: 2, breakAfter: .hyphen)
    let segments = words([21.5, 21.5, 21.5, 21.5]) + [hyphen] + words([20])
    let after = { (isHyphenated: Bool) in
      ends(segments, spacing, after: LineEnding(fitness: .normal, isHyphenated: isHyphenated)) { _ in 100 }
    }
    #expect(after(false) == [5, 6])
    #expect(after(true) == [4, 6])
  }

  @Test func theRestOfAParagraphBreaksAsItDidInTheWhole() {
    var random = SeededRandom()
    for _ in 0..<400 {
      let segments = (0..<40).map { _ in
        let width = Double.random(in: 5...40, using: &random)
        return Int.random(in: 0..<3, using: &random) == 0
          ? LineSegment(width: width, widthAtLineEnd: width + 4, breakAfter: .hyphen)
          : LineSegment(width: width + 3, widthAtLineEnd: width, gaps: 1)
      }
      let whole = ParagraphLines(segments, goal: spacing) { _ in 100 }.lines
      for (i, line) in whole.enumerated().dropLast() {
        let from = line.segments.upperBound
        let rest = ends(Array(segments[from...]), spacing, after: line.ending) { _ in 100 }
        #expect(rest.map { $0 + from } == whole[(i + 1)...].map(\.segments.upperBound))
      }
    }
  }
}

private struct SeededRandom: RandomNumberGenerator {
  private var state: UInt64 = 0x9E37_79B9_7F4A_7C15

  mutating func next() -> UInt64 {
    state ^= state << 13
    state ^= state >> 7
    state ^= state << 17
    return state
  }
}
