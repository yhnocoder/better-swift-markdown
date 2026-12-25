import CoreGraphics
import Foundation
import MarkdownCore
import Testing

@testable import MarkdownUI

@Suite(.timeLimit(.minutes(1)))
struct FormulaFittingTests {
  private static let long = "a + b + c + d + e + f + g + h = i + j + k + l + m + n + o + p + q + r"

  private func formulas(_ source: String, width: CGFloat, _ overflow: Overflow) -> [CGRect] {
    _ = testFonts
    let document = MarkdownDocument(source)
    var preparer = BlockPreparer(
      typography: testTheme.typography, resources: MathResources(math: engines), info: nil, source: source)
    let rows = BlockRows(preparer.top(document.blocks[0]), width: .limited(width), overflow: overflow)
    return PlacedRows(rows, at: 0).items.compactMap { if case .math = $0 { $0.bounds } else { nil } }
  }

  @Test(arguments: ["$$\n\(long)\n$$", "text $$\(long)$$ text"])
  func aWideFormulaIsBrokenOnlyWhenItMustFit(_ source: String) throws {
    let wide = try #require(formulas(source, width: 200, .allow).first)
    #expect(wide.width > 200)
    let fitted = try #require(formulas(source, width: 200, .fit).first)
    #expect(fitted.width <= 200 && fitted.height > 1.5 * wide.height)
    #expect(abs(fitted.midX - 100) < 0.01)
    #expect(formulas(source, width: 600, .fit) == formulas(source, width: 600, .allow))
  }

  @Test func aBrokenFormulaKeepsClearOfItsTag() {
    for width in stride(from: 150 as CGFloat, through: 500, by: 25) {
      let found = formulas("$$\n\(Self.long) \\tag{12}\n$$", width: width, .fit)
      #expect(found.count == 2)
      #expect(found[0].minX >= 0 && found[0].maxX < found[1].minX, "\(width)")
      #expect(abs(found[1].maxX - width) < 0.01)
    }
  }

  @Test func aFormulaThatCannotBeBrokenKeepsItsPicture() {
    let source = "$$\n\\begin{matrix} \(Array(repeating: "x", count: 20).joined(separator: " & ")) \\end{matrix}\n$$"
    #expect(formulas(source, width: 100, .fit).first?.size == formulas(source, width: 100, .allow).first?.size)
  }

  @Test func breakingAFormulaLeavesTheNextOneAsItWas() throws {
    let aligned = "\\begin{aligned} a &= b + c \\\\ d &= e \\end{aligned}"
    let fresh = try JSEngines(script: #require(MarkdownAssets.enginesScript), engines: 1)
    let used = try JSEngines(script: #require(MarkdownAssets.enginesScript), engines: 1)
    _ = used.typeset(Self.long, display: true, preamble: "", lineWidthEms: 2)
    #expect(
      used.typeset(aligned, display: true, preamble: "") == fresh.typeset(aligned, display: true, preamble: ""))
  }

  @Test func anEnvironmentThatFillsItsLineTakesTheWidthGiven() {
    let source = "\\begin{flalign} a &= b & c &= d \\end{flalign}"
    guard case .ok(let picture) = engines!.typeset(source, display: true, preamble: "", lineWidthEms: 12) else {
      Issue.record("did not typeset")
      return
    }
    #expect(abs(picture.width - 12) < 0.01)
  }
}
