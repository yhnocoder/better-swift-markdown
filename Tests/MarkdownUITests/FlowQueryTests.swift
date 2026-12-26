import CoreGraphics
import Foundation
import MarkdownCore
import Testing

@testable import MarkdownUI

@Suite(.timeLimit(.minutes(1)))
struct FlowQueryTests {
  private static let source = """
    # Title

    First [a link](https://example.com) and $x^2$ and [[Sealed]] in a paragraph that is long enough to wrap a few times.

    - [x] done
    - [ ] open
    - [ ] third

    $$
    a + b = c
    $$

    ![](small.png)

    | h1 | h2 |
    |---|---|
    | r1 | s1 |
    | r2 | s2 |
    | r3 | s3 |

    \(FlowTests.prose)
    """

  private let flow = FlowTests.flow(FlowQueryTests.source)
  private var region: MarkdownRegion { MarkdownRegion(width: 500, height: 330, columns: 2, gap: 20) }
  private func offset(of text: String) -> Int { (Self.source as NSString).range(of: text).location }

  @Test func everyShownCharacterIsFoundWhereItIsDrawn() {
    for page in Pages(flow, region: { _ in region }).fragments {
      for line in page.lines where line.baseline != nil && line.source.count > 1 {
        let offset = line.source.lowerBound
        let rects = page.selectionRects(offset..<offset + 1).filter { !$0.isRepeated }
        #expect(rects.count == 1 && rects.allSatisfy { line.frame.insetBy(dx: -1, dy: -1).contains($0.rect) })
        guard let rect = rects.first?.rect,
          case .text(let found) = page.hit(CGPoint(x: rect.minX + 1, y: rect.midY))
        else { continue }
        #expect(found == offset)
      }
    }
  }

  @Test func aSelectionOverPagesCoversEveryLineOnce() {
    let pages = Pages(flow) { _ in region }.fragments
    let everything = 0..<(Self.source as NSString).length
    for page in pages {
      let rects = page.selectionRects(everything).filter { !$0.isRepeated }.map(\.rect)
      for line in page.lines where line.baseline != nil && !line.source.isEmpty {
        #expect(rects.contains { $0.intersects(line.frame) })
      }
    }
  }

  @Test func linksReferencesTasksImagesAndFormulasAreHit() throws {
    let page = flow.fill(MarkdownRegion(width: 300, height: 2_000))
    let middle = { (text: String) -> CGPoint in
      let start = offset(of: text)
      let rect = page.selectionRects(start..<start + 1)[0].rect
      return CGPoint(x: rect.minX + 2, y: rect.midY)
    }
    #expect(page.hit(middle("a link")) == .link(url: "https://example.com"))
    #expect(page.hit(middle("[[Sealed]]")) == .ref(label: "Sealed", target: nil))
    let image = try #require(page.images.first).frame
    #expect(page.hit(CGPoint(x: image.midX, y: image.midY)) == .image(src: "small.png", nth: 0))
    let hitInline = page.formula(at: middle("$x^2$"))
    let inline = try #require(hitInline)
    #expect(
      (Self.source as NSString).substring(with: NSRange(location: inline.source.lowerBound, length: 5)) == "$x^2$")
    let formulas = page.lines.filter(\.isFormula)
    let block = try #require(formulas.first)
    #expect(page.formula(at: CGPoint(x: block.frame.midX, y: block.frame.midY))?.source == block.source)
    let third = middle("third")
    #expect(page.hit(CGPoint(x: 8, y: third.y)) == .task(nth: 2))
  }

  @Test func tasksAreCountedAcrossRegions() throws {
    let list = (0..<9).map { "- [ ] t\($0)" }.joined(separator: "\n")
    let pages = Pages(FlowTests.flow(list + "\n\ntext\n\n" + list)) { _ in
      MarkdownRegion(width: 300, height: 70, columns: 2, gap: 10)
    }
    var next = 0
    for page in pages.fragments {
      page.items.forEach(in: LocalSpace()) { item, space in
        guard case .checkbox(let r, _, _) = item else { return }
        let box = space.toOuter(r)
        #expect(page.hit(CGPoint(x: box.midX, y: box.midY)) == .task(nth: next))
        next += 1
      }
    }
    #expect(next == 18)
  }

  @Test func aPointBesideOrBelowAColumnGoesToTheNearestOne() throws {
    var region = region
    region.height = 600
    region.balance = .never
    let page = FlowTests.flow(FlowTests.prose).fill(region)
    let left = page.lines.filter { $0.column == 0 }
    let first = try #require(left.last)
    guard case .text(let below) = page.hit(CGPoint(x: 5, y: 5_000)) else { return #expect(Bool(false)) }
    #expect(below == first.source.upperBound || below == first.source.upperBound - 1)
    let line = page.lines[1]
    guard case .text(let beside) = page.hit(CGPoint(x: region.columns[0].width + 5, y: line.frame.midY)) else {
      return #expect(Bool(false))
    }
    #expect(line.source.contains(beside) || beside == line.source.upperBound)
  }

  @Test func breakPlacesKeepTheRules() {
    let page = FlowTests.flow("## h\n\na<br>b<br>c<br>d<br>e").fill(MarkdownRegion(width: 300, height: 600))
    #expect(page.breakPlaces().map(\.y) == [2, 3, 5].map { page.lines[$0].frame.maxY })
  }

  @Test func whatIsSelectedIsCopiedWithoutRepeatedHeaders() {
    let pages = Pages(flow) { _ in MarkdownRegion(width: 300, height: 120) }.fragments
    let repeated = pages.flatMap(\.lines).filter(\.isRepeated)
    #expect(!repeated.isEmpty)
    let start = offset(of: "| r1")
    let end = offset(of: "| r3")
    let copied = MarkdownEditing.copy(start..<end, in: flow.document)
    #expect(copied.contains("r2") && !copied.contains("h1"))
  }
}
