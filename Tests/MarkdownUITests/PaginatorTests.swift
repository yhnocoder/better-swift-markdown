import CoreGraphics
import Foundation
import MarkdownCore
import Synchronization
import Testing

@testable import MarkdownUI

func rounded(_ values: [some Any]) -> [String] {
  values.map { value in
    "\(value)".replacing(/-?\d+\.\d+(e-?\d+)?/) { match in
      let number = Double(match.output.0)!
      return "\((number * 1000).rounded() / 1000 + 0)"
    }
  }
}

extension MarkdownFragment {
  var fullDump: [String] {
    var dump = BaselineDump(theme: testTheme)
    for case .group(_, let inner) in items { dump.items(inner, runs: false, indent: "") }
    return dump.lines + rounded(lines) + rounded(blockFrames) + rounded(images) + rounded(links) + rounded(forced)
      + rounded(relaxed)
  }
}

extension MarkdownPage {
  var fullDump: [String] { ["\(index) \(size)"] + parts.flatMap { ["\($0.origin)"] + $0.fragment.fullDump } }
}

extension MarkdownPaginator {
  func allPages() async throws -> [MarkdownPage] {
    var out: [MarkdownPage] = []
    while let page = try await page(at: out.count) { out.append(page) }
    return out
  }
}

@Suite(.timeLimit(.minutes(1)))
struct PaginatorTests {
  static let everything = BaselineDocument.all.map(\.source).joined(separator: "\n\n")

  static func region(_ height: CGFloat = 300, columns: Int = 1, width: CGFloat = 400) -> MarkdownRegion {
    MarkdownRegion(width: width, height: height, columns: columns, gap: 20)
  }

  static func template(_ regions: MarkdownRegion...) -> PageTemplate {
    var y: CGFloat = 20
    let placed = regions.map { region in
      defer { y += region.height + 20 }
      return PlacedRegion(origin: CGPoint(x: 30, y: y), region: region)
    }
    return PageTemplate(size: CGSize(width: 460, height: y), regions: placed)
  }

  static func paragraphs(_ count: Int) -> String {
    (0..<count).map { "Paragraph \($0) says the same few words as the others." }.joined(separator: "\n\n")
  }

  @Test(arguments: BaselineDocument.all) func pagesAreTheRegionsFilledByHand(_ sample: BaselineDocument) async throws {
    for columns in [1, 2] {
      let region = Self.region(260, columns: columns, width: 480)
      let flow = FlowTests.flow(sample.source)
      let byHand = Pages(flow) { _ in region }
      let pages = try await MarkdownPaginator(flow) { _ in Self.template(region) }.allPages()
      #expect(byHand.isOver && pages.count == byHand.fragments.count)
      for (page, fragment) in zip(pages, byHand.fragments) {
        #expect(page.parts.map(\.fragment.fullDump) == [fragment.fullDump])
      }
    }
  }

  @Test func aPageLaidOutAgainIsTheSame() async throws {
    let flow = FlowTests.flow(Self.everything)
    let first = MarkdownPaginator(flow) { _ in Self.template(Self.region(100)) }
    let pages = try await first.allPages()
    #expect(pages.count > 40 && first.pageCount == pages.count)
    for page in pages.reversed() { #expect(try await first.page(at: page.index)?.fullDump == page.fullDump) }
    #expect(try await first.page(at: pages.count) == nil)
    #expect(try await first.page(at: -1) == nil)
  }

  @Test func facingPagesSwapTheirSideMargins() async throws {
    let flow = FlowTests.flow(Self.paragraphs(60))
    let size = CGSize(width: 500, height: 400)
    let margins = PageMargins.facing(top: 40, bottom: 50, inside: 70, outside: 30)
    let pages = try await MarkdownPaginator(flow, page: size, margins: margins, columns: 2, gap: 10).allPages()
    #expect(pages.count > 2)
    #expect(pages[0].parts[0].origin == CGPoint(x: 70, y: 40) && pages[1].parts[0].origin == CGPoint(x: 30, y: 40))
    #expect(pages[0].parts[0].fragment.region == MarkdownRegion(width: 400, height: 310, columns: 2, gap: 10))
    let leftFirst = PageMargins.facing(top: 0, bottom: 0, inside: 70, outside: 30, firstPageIsRight: false)
    #expect(leftFirst.sides(ofPage: 0) == PageMargins.Sides(left: 30, right: 70))
  }

  @Test func aRegionBreakTurnsThePageAndAColumnBreakGoesToTheNextRegion() async throws {
    for kind in [Break.region, .column] {
      let flow = FlowTests.flow("one\n\ntwo\n\nthree") { block in
        var rule = BlockRule()
        if block.range.lowerBound == 5 { rule.breakBefore = kind }
        return rule
      }
      let pages = try await MarkdownPaginator(flow) { _ in
        Self.template(Self.region(100), Self.region(100), Self.region(100))
      }.allPages()
      let text = pages.map { $0.parts.map(\.fragment.shownText) }
      #expect(text == (kind == .region ? [[["one"]], [["two", "three"]]] : [[["one"], ["two", "three"]]]))
    }
  }

  @Test(arguments: [0, 2, 6]) func aSideFigureOnItsOwnRowDoesNotHideTheBreakBelowIt(_ above: Int) async throws {
    let source = "\(Self.paragraphs(above))\n\n![](small.png)\n\nturned\n\nlast"
    let flow = FlowTests.flow(source) { block in
      var rule = BlockRule()
      if block.onlyImage != nil { rule.placement = .wrap(side: .left, width: 390, spacing: 8) }
      if block.inlineText?.string == "turned" { rule.breakBefore = .region }
      return rule
    }
    let pages = try await MarkdownPaginator(flow) { _ in
      Self.template(Self.region(100), Self.region(100), Self.region(100))
    }.allPages()
    #expect(pages.count == 2)
    #expect(pages[0].images.count == 1 && pages[1].images.isEmpty)
    #expect(pages[1].parts.map(\.fragment.shownText) == [["turned", "last"]])
  }

  @Test func pagesWithoutRegionsAreBlankAndTheTextGoesOn() async throws {
    let flow = FlowTests.flow(Self.paragraphs(20))
    let noColumns = MarkdownRegion(columns: [], height: 100)
    let paginator = MarkdownPaginator(flow) { page in
      switch page {
      case 0, 3: Self.template()
      case 1: Self.template(noColumns)
      default: Self.template(Self.region(100))
      }
    }
    let pages = try await paginator.allPages()
    #expect(pages.prefix(4).map(\.isEmpty) == [true, true, false, true])
    #expect(pages[0].hit(.zero) == nil && pages[0].sourceRange == nil)
    #expect(try await paginator.page(containing: 0) == 2)
    let plain = Pages(flow) { _ in Self.region(100) }
    #expect(pages.flatMap(\.parts).flatMap(\.fragment.shownText) == plain.fragments.flatMap(\.shownText))
  }

  @Test func runningOutOfRegionsIsAnErrorOnlyWhileSomethingIsLeft() async throws {
    let onlyFirst: @Sendable (Int) -> PageTemplate = { page in
      page == 0 ? Self.template(Self.region(100)) : Self.template()
    }
    let short = MarkdownPaginator(FlowTests.flow("one"), template: onlyFirst)
    try await short.layoutAll()
    #expect(short.pageCount == 1)

    let long = MarkdownPaginator(FlowTests.flow(Self.paragraphs(20)), template: onlyFirst)
    await #expect(throws: MarkdownPaginationError.noProgress(page: 101)) { try await long.layoutAll() }
    #expect(long.pageCount == nil)

    let figure = FlowTests.flow("one\n\n![](wide.png)") { block in
      var rule = BlockRule()
      if block.onlyImage != nil { rule.placement = .top(maximumLead: 0) }
      return rule
    }
    let waiting = MarkdownPaginator(figure, template: onlyFirst)
    await #expect(throws: MarkdownPaginationError.noProgress(page: 101)) { try await waiting.layoutAll() }

    let never = MarkdownPaginator(FlowTests.flow("one")) { _ in Self.template() }
    await #expect(throws: MarkdownPaginationError.noProgress(page: 100)) { try await never.page(at: 200) }
  }

  @Test func anEmptyDocumentHasOneEmptyPage() async throws {
    let paginator = MarkdownPaginator(FlowTests.flow("")) { _ in Self.template(Self.region()) }
    #expect(try await paginator.allPages().map(\.isEmpty) == [true])
    #expect(try await paginator.page(containing: 0) == nil)
  }

  static func pagesShowing(_ offset: Int, in pages: [MarkdownPage]) -> [Int] {
    pages.filter { page in
      page.selectionRects(offset..<(offset + 1)).contains { !$0.isRepeated && $0.rect.width > 0.5 }
    }.map(\.index)
  }

  @Test(arguments: BaselineDocument.all) func thePageOfAnOffsetIsTheOneThatShowsIt(_ sample: BaselineDocument)
    async throws
  {
    let flow = FlowTests.flow(sample.source) { block in
      var rule = BlockRule()
      if block.onlyImage != nil { rule.placement = .top(maximumLead: 3) }
      return rule
    }
    let paginator = MarkdownPaginator(flow) { _ in Self.template(Self.region(150, columns: 2)) }
    let pages = try await paginator.allPages()
    var checked = 0
    for offset in stride(from: 0, to: sample.source.utf16.count, by: 3) {
      let shown = Self.pagesShowing(offset, in: pages)
      guard shown.count == 1 else { continue }
      checked += 1
      #expect(try await paginator.page(containing: offset) == shown[0], "\(offset)")
      #expect(pages.indices.filter { pages[$0].parts[0].fragment.shows(offset) } == shown, "\(offset)")
    }
    #expect(checked > 0)
    #expect(try await paginator.page(containing: sample.source.utf16.count + 9) != nil)
  }

  @Test func aPlaceClickedIsOnThePageItWasClickedOn() async throws {
    let paginator = MarkdownPaginator(FlowTests.flow(Self.paragraphs(40))) { _ in Self.template(Self.region(100)) }
    var ends = 0
    for page in try await paginator.allPages() {
      for line in page.parts[0].fragment.lines {
        let place = CGPoint(x: 425, y: page.parts[0].origin.y + line.frame.midY)
        guard case .text(let offset) = page.hit(place) else { continue }
        if paginator.flow.document.blocks.contains(where: { $0.range.upperBound == offset }) { ends += 1 }
        #expect(try await paginator.page(containing: offset) == page.index, "\(offset)")
      }
    }
    #expect(ends > 30)
  }

  @Test func aFormulaShownAsItsSourceIsWhereItIsWritten() async throws {
    let flow = FlowTests.flow(Self.paragraphs(12) + "\n\n$$\n\\frac{\n$$\n\nAfter.")
    let paginator = MarkdownPaginator(flow) { _ in Self.template(Self.region(100)) }
    let last = try #require(try await paginator.allPages().last)
    let formula = flow.document.blocks[12].range
    #expect(last.parts[0].fragment.lines.contains { $0.source == formula })
    #expect(try #require(last.sourceRange).lowerBound > 0)
    #expect(try await paginator.page(containing: formula.lowerBound + 3) == last.index)
  }

  @Test func aCellIsFoundByItsOwnProgressNotItsRows() async throws {
    let long = (0..<150).map { "word\($0)" }.joined(separator: " ")
    let source = "| a | b |\n|---|---|\n| \(long) | short |\n| \(long) | \(long) |"
    let paginator = MarkdownPaginator(FlowTests.flow(source)) { _ in Self.template(Self.region(200)) }
    let pages = try await paginator.allPages()
    #expect(pages.count > 3)
    let text = source as NSString
    var checked = 0
    for word in ["a", "short"] + (0..<150).map({ "word\($0) " }) {
      var from = 0
      while true {
        let found = text.range(of: word, range: NSRange(location: from, length: text.length - from))
        guard found.location != NSNotFound else { break }
        from = NSMaxRange(found)
        let shown = Self.pagesShowing(found.location, in: pages)
        guard shown.count == 1 else { continue }
        checked += 1
        #expect(try await paginator.page(containing: found.location) == shown[0], "\(word)")
      }
    }
    #expect(checked > 300)
    #expect(try await paginator.page(containing: 2) == 0)
  }

  @Test func theListsOfForcedAndRelaxedItemsNameTheirPages() async throws {
    let flow = FlowTests.flow(Self.paragraphs(6) + "\n\n![](tall.png)") { block in
      var rule = BlockRule()
      rule.minimumScale = 1
      return rule
    }
    let paginator = MarkdownPaginator(flow) { _ in Self.template(Self.region(120)) }
    let pages = try await paginator.allPages()
    let byPage = pages.flatMap { page in
      page.parts.flatMap(\.fragment.forced).map { PagedOversizedItem(item: $0, page: page.index) }
    }
    #expect(!byPage.isEmpty && paginator.forced == byPage)
    let relaxed = pages.flatMap { page in
      page.parts.flatMap(\.fragment.relaxed).map { PagedRelaxedRule(rule: $0, page: page.index) }
    }
    #expect(paginator.relaxed == relaxed)
  }

  @Test func headingsHaveTheirTextLevelAndPage() async throws {
    let body = Self.paragraphs(12)
    let source =
      "# One **bold** `code` $x^2$ :smile:\n\n\(body)\n\n### See [[Sealed]] and [a link](https://a.b)\n\n\(body)"
    let paginator = MarkdownPaginator(FlowTests.flow(source)) { _ in Self.template(Self.region(200)) }
    let headings = try await paginator.headings()
    #expect(headings.map(\.heading.text) == ["One bold code x^2 😄", "See Sealed title and a link"])
    #expect(headings.map(\.heading.level) == [1, 3])
    for heading in headings {
      let pages = try await paginator.allPages()
      #expect(Self.pagesShowing(heading.heading.source.lowerBound + 4, in: pages) == [heading.page])
    }
  }

  @Test func anAnnotatedHeadingHasTheWordsItShows() async throws {
    let source = "# {about **the** [[Sealed]]|note|red}\n\n## {# x|note|red} and {a $x$|b|blue}"
    let headings = try await MarkdownPaginator(FlowTests.flow(source)) { _ in Self.template(Self.region()) }.headings()
    #expect(headings.map(\.heading.text) == ["about the Sealed title", "# x and a x"])
  }

  @Test func linksKnowTheirTargetAndEveryLineTheyAreOn() async throws {
    let words = (0..<30).map { "w\($0)" }.joined(separator: " ")
    let source = "A [\(words)](https://a.b/c) and [[Sealed]] end."
    let pages = try await MarkdownPaginator(FlowTests.flow(source)) { _ in Self.template(Self.region()) }.allPages()
    let links = pages[0].links
    #expect(links.map(\.target) == [.url("https://a.b/c"), .reference(label: "Sealed", target: nil)])
    #expect(links[0].rects.count > 1 && links[1].rects.count == 1)
    for link in links {
      for rect in link.rects {
        #expect(rect.minX >= 29 && rect.maxX <= 431)
        let hit = try #require(pages[0].hit(CGPoint(x: rect.midX, y: rect.midY)))
        #expect("\(hit)".contains(link.target == .url("https://a.b/c") ? "https://a.b/c" : "Sealed"))
      }
    }
  }

  @Test func aPageAnswersInItsOwnCoordinates() async throws {
    let source = "First words.\n\n$$x^2$$\n\n" + Self.paragraphs(10)
    let pages = try await MarkdownPaginator(FlowTests.flow(source)) { _ in
      Self.template(Self.region(80), Self.region(200))
    }.allPages()
    let page = pages[0]
    #expect(page.parts.count == 2)
    for part in page.parts {
      let line = try #require(part.fragment.lines.first { $0.source.count > 3 })
      let rect = try #require(page.selectionRects(line.source).first?.rect)
      #expect(rect.minY >= part.origin.y - 0.01 && rect.minX >= part.origin.x - 0.01)
    }
    let formulas = page.parts.flatMap { part in
      stride(from: 0, to: 80, by: 4).compactMap { page.formula(at: CGPoint(x: 230, y: part.origin.y + CGFloat($0))) }
    }
    #expect(formulas.contains { $0.frame.minY >= 20 })
  }

  @Test func layingOutCanBeCancelledAndGoneOnWith() async throws {
    let paginator = MarkdownPaginator(FlowTests.flow(Self.everything)) { _ in Self.template(Self.region(120)) }
    let all = Task { try await paginator.layoutAll() }
    while paginator.pagesLaidOut < 3 { try await Task.sleep(for: .milliseconds(1)) }
    all.cancel()
    await #expect(throws: CancellationError.self) { try await all.value }
    #expect(paginator.pageCount == nil)
    try await paginator.layoutAll()
    let whole = Pages(paginator.flow, atMost: 2000) { _ in Self.region(120) }
    #expect(paginator.pageCount == whole.fragments.count)
  }

  @Test func manyCallersGetTheSamePagesAndNoneWaitsForTheWholeText() async throws {
    let flow = FlowTests.flow(Self.everything)
    let calls = Mutex([Int: Int]())
    let paginator = MarkdownPaginator(flow) { page in
      calls.withLock { $0[page, default: 0] += 1 }
      return Self.template(Self.region(120))
    }
    let all = Task { try await paginator.layoutAll() }
    _ = try await paginator.page(at: 0)
    #expect(paginator.pageCount == nil)
    let dumps = try await withThrowingTaskGroup(of: (Int, [String]?).self) { group in
      for i in 0..<60 { group.addTask { (i % 20, try await paginator.page(at: i % 20)?.fullDump) } }
      return try await group.reduce(into: [Int: Set<[String]>]()) { $0[$1.0, default: []].insert($1.1 ?? []) }
    }
    try await all.value
    #expect(dumps.count == 20 && dumps.values.allSatisfy { $0.count == 1 })
    #expect(calls.withLock { $0[0]! } >= 1)
  }
}
