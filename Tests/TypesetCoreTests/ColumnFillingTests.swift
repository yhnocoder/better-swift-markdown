import Testing

@testable import TypesetCore

@Suite struct ColumnFillingTests {
  func fill(
    _ rows: [ColumnRow], height: Double, before: Int = 2, after: Int = 2, givingUp: KeepRule? = nil
  ) -> ColumnFiller.Attempt {
    ColumnFiller(height: height, linesBeforeBreak: before, linesAfterBreak: after).fill(
      givingUp: givingUp, rowAt: { index, _ in index < rows.count ? rows[index] : nil },
      linesLeftInParagraph: { i in rows[(i + 1)...].prefix { $0.paragraph == rows[i].paragraph }.count })
  }

  func paragraph(_ id: Int, _ lines: Int, gap: Double = 0) -> [ColumnRow] {
    (0..<lines).map { ColumnRow(gapBefore: $0 == 0 ? gap : 0, height: 10, paragraph: id) }
  }

  func heading(_ needed: Int = 2) -> ColumnRow { ColumnRow(height: 10, role: .heading, linesNeededAfter: needed) }

  @Test func rowsThatAllFitLeaveNothing() {
    let filling = fill(paragraph(1, 3), height: 30).filling
    #expect(filling?.rowCount == 3 && filling?.height == 30 && filling?.holdsEveryRow == true)
  }

  @Test func theSpaceBeforeTheFirstRowIsDropped() {
    let rows = paragraph(1, 2, gap: 8) + paragraph(2, 2, gap: 8)
    #expect(fill(rows, height: 48).filling?.height == 48)
    #expect(fill(rows, height: 47).filling?.rowCount == 2)
  }

  @Test func aParagraphKeepsLinesOnBothSidesOfABreak() {
    #expect(fill(paragraph(1, 6), height: 50).filling?.rowCount == 4)
    #expect(fill(paragraph(0, 4) + paragraph(1, 6), height: 50).filling?.rowCount == 4)
    #expect(fill(paragraph(0, 4) + paragraph(1, 3), height: 60).filling?.rowCount == 4)
  }

  @Test func aHeadingStaysWithTheLinesAfterIt() {
    let rows = paragraph(1, 4) + [heading()] + paragraph(2, 5)
    #expect(fill(rows, height: 50).filling?.rowCount == 4)
    #expect(fill(rows, height: 60).filling?.rowCount == 4)
    #expect(fill(rows, height: 70).filling?.rowCount == 7)
  }

  @Test func theLinesAfterAHeadingMayBeSeveralParagraphs() {
    let rows = [heading()] + paragraph(1, 1) + paragraph(2, 1) + paragraph(3, 1)
    #expect(fill(rows, height: 20).filling == nil)
    #expect(fill(rows, height: 30).filling?.rowCount == 3)
  }

  @Test func aShortSectionDoesNotHoldTheNextHeading() {
    let rows = [heading()] + paragraph(1, 1) + [heading()] + paragraph(2, 4)
    #expect(fill(rows, height: 30).filling?.rowCount == 2)
  }

  @Test func aFigureIsEnoughAfterAHeadingAndASeparatorIsNot() {
    let figure = ColumnRow(height: 10, role: .figure)
    let separator = ColumnRow(height: 1, role: .separator)
    #expect(fill([heading(), figure] + paragraph(1, 4), height: 20).filling?.rowCount == 2)
    #expect(fill([heading(), separator] + paragraph(1, 4), height: 21).filling == nil)
  }

  @Test func rulesAreGivenUpFromTheLeastImportant() {
    let kept = paragraph(1, 5).map {
      var row = $0
      row.isKeptWithNext = true
      return row
    }
    #expect(fill(kept, height: 30, givingUp: .headingWithBody).filling == nil)
    let broken = fill(kept, height: 40, givingUp: .keepTogether).filling
    #expect(broken?.rowCount == 4 && broken?.brokenRules == [.keepTogether, .paragraphLines])
    let rows = [heading()] + paragraph(1, 4)
    #expect(fill(rows, height: 20, givingUp: .paragraphLines).filling == nil)
    #expect(fill(rows, height: 20, givingUp: .headingWithBody).filling?.rowCount == 2)
  }

  @Test func aCutTakesItsPadding() {
    let code = (0..<6).map {
      ColumnRow(
        height: 10, padding: .init(above: $0 == 0 ? 5 : 0, below: $0 == 5 ? 5 : 0),
        paddingAtCut: .init(above: $0 == 0 ? 0 : 5, below: $0 == 5 ? 0 : 5))
    }
    #expect(fill(code, height: 40).filling?.rowCount == 3)
    #expect(fill(code, height: 40).filling?.height == 40)
    #expect(fill(Array(code[3...]), height: 40).filling?.holdsEveryRow == true)
    #expect(fill(code, height: 69).filling?.rowCount == 5)
  }

  @Test func aRowTallerThanTheColumnIsLeft() {
    let attempt = fill([ColumnRow(height: 50)], height: 40, givingUp: .keepTogether)
    #expect(attempt.filling == nil && attempt.nextHeight == 50)
  }

  @Test func rowsAreMadeOnlyAsFarAsTheyAreNeeded() {
    var last = 0
    _ = ColumnFiller(height: 100, linesBeforeBreak: 1, linesAfterBreak: 1).fill(
      rowAt: { index, _ in
        last = index
        return ColumnRow(height: 10)
      }, linesLeftInParagraph: { _ in 5 })
    #expect(last <= 11)
  }

  private func columns(_ rows: [ColumnRow], count: Int, height: Double) -> (result: [Int]?, nextHeight: Double?) {
    var counts: [Int] = []
    var next: Double?
    var rest = rows[...]
    for _ in 0..<count where !rest.isEmpty {
      let attempt = fill(Array(rest), height: height)
      next = [next, attempt.nextHeight].compactMap { $0 }.min()
      guard let filling = attempt.filling else { return (nil, next) }
      counts.append(filling.rowCount)
      rest = rest.dropFirst(filling.rowCount)
    }
    return (rest.isEmpty ? counts : nil, next)
  }

  @Test(arguments: [2, 3]) func theBalancedHeightIsTheSmallestThatHoldsEverything(_ count: Int) {
    for seed in 1...60 {
      var rows: [ColumnRow] = []
      for id in 0..<(1 + seed % 5) {
        if (seed + id) % 3 == 0 { rows.append(heading()) }
        rows += paragraph(id, 1 + (seed * 7 + id * 5) % 9, gap: Double(seed % 4))
      }
      let total = rows.reduce(0) { $0 + $1.height }
      let found = ColumnBalance.smallestHeight(from: total / Double(count), below: total * 2) { height in
        let (result, next) = columns(rows, count: count, height: height)
        return (result.map { _ in height }, next)
      }
      let everyHeight = stride(from: 0, through: total * 2, by: 0.5)
      let smallest = everyHeight.first { columns(rows, count: count, height: $0).result != nil }
      #expect(found != nil && abs((found ?? 0) - (smallest ?? -9)) < 0.51, "\(seed)")
    }
  }
}
