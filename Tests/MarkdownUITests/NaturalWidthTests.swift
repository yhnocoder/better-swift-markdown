import CoreGraphics
import MarkdownCore
import Testing

@testable import MarkdownUI

@Suite struct NaturalWidthTests {
  func blocks(_ source: String, _ info: MDLayoutInfo? = nil) -> BlockLayout {
    _ = testFonts
    return BlockLayout(
      MarkdownDocument(source), width: 332, theme: testTheme, layout: info, resources: BaselineResources(math: nil))
  }

  func natural(_ source: String, _ info: MDLayoutInfo? = nil) -> MarkdownLayout {
    _ = testFonts
    return MarkdownLayout.make(
      MarkdownDocument(source), width: nil, theme: testTheme, layout: info, resources: BaselineResources(math: nil))
  }

  @Test func anImageWithAPercentageWidthTakesItsShareOfTheTextsWidth() throws {
    let words = "A line of text that decides how wide the document is"
    let l = natural("\(words)\n\n![a](small.png){width=50%}")
    #expect(l.size.width == natural(words).size.width)
    let image = try #require(l.images.first).frame
    #expect(abs(image.width - l.size.width / 2) < 0.001)
    #expect(abs(image.midX - l.size.width / 2) < 0.001)
  }

  @Test func anImageWithAPercentageWidthDoesNotCountInTheWidestLine() {
    let with = blocks("Text ![a](small.png){width=50%}").widestLine(at: nil)
    let without = blocks("Text ").widestLine(at: nil)
    #expect(with >= without && with < without + 10, "\(with) and \(without)")
  }

  @Test(arguments: [
    "| A | B |\n|---|---|\n| ![a](small.png){width=100%} | text |",
    "| A long heading | B |\n|---|---|\n| ![a](small.png){width=50%} | ![b](small.png){width=100%} |",
    "| A | B |\n|---|---|\n| words ![a](small.png){width=100%} | ![b](small.png) |",
    "- item\n\n  | A | B |\n  |---|---|\n  | ![a](small.png){width=100%} | text |",
    "A line of text that is much wider than the table\n\n| A | B |\n|---|---|\n| ![a](small.png){width=100%} | text |",
  ])
  func aTableHoldsItsPercentageImagesInTheirCells(_ source: String) throws {
    let l = natural(source)
    #expect(l.laid.items.allSatisfy { $0.bounds.maxX <= l.size.width + 0.01 })
    for image in l.images {
      let cell = try #require(
        l.laid.caretTexts.first {
          $0.frame.minY <= image.frame.midY && $0.frame.maxY >= image.frame.midY
            && $0.frame.minX <= image.frame.midX && $0.frame.maxX >= image.frame.midX
        })
      #expect(image.frame.width > 0 && image.frame.minX >= cell.frame.minX - 0.01)
      #expect(image.frame.maxX <= cell.frame.maxX + 0.01)
    }
  }

  @Test func anImageAtItsOwnWidthCounts() {
    #expect(natural("![a](wide.png)").size.width == 800)
    #expect(blocks("![a](wide.png)").widestLine(at: nil) == 800)
  }

  @Test func aColumnNarrowedByHandLeavesTheOthersUnwrapped() {
    let table = "| a long first column of several words | a second column of words |\n|---|---|\n| 1 | 2 |"
    let l = natural(table, MDLayoutInfo(tables: [.init(cols: [60, nil])]))
    let second = l.laid.caretTexts.first { $0.display.string.string.hasPrefix("a second") }
    #expect(second?.lines.count == 1)
  }

  @Test func wrappedCodeKeepsItsTrailingSpacesOnTheLine() {
    let l = natural("```\nx = 1      \n```", MDLayoutInfo(wrap: [0]))
    #expect(l.laid.caretTexts.map(\.lines.count) == [1])
  }

  static let withoutPercentageWidths = BaselineDocument.all.filter { !$0.source.contains("%}") }

  @Test(arguments: withoutPercentageWidths)
  func theWidestLineIsTheSameMeasuredAndLaidOut(_ d: BaselineDocument) {
    let measured = blocks(d.source, d.info).widestLine(at: nil)
    #expect(abs(measured - natural(d.source, d.info).widestLine) < 0.001)
  }
}
