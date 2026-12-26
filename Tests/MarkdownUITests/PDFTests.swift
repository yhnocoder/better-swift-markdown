import CoreGraphics
import Foundation
import MarkdownCore
import PDFKit
import Synchronization
import Testing

@testable import MarkdownUI

@Suite(.timeLimit(.minutes(1)))
struct PDFTests {
  static func temporaryFile() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "pdf-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder.appending(path: "book.pdf")
  }

  static let source = """
    # First heading

    To [the web](https://example.com/a), [[Late]], [below](#same) and [a file](notes.md).

    The place on the same page.

    \(PaginatorTests.paragraphs(14))

    ### A deep heading

    \(PaginatorTests.paragraphs(14))

    ## 第二节 of the text

    The late place, and back to [[Early]].
    """

  static func offset(of text: String) -> Int { (source as NSString).range(of: text).location }

  static let destinations: @Sendable (MarkdownLink) -> LinkDestination? = { link in
    switch link.target {
    case .reference("Late", _): .source(offset(of: "The late place"))
    case .reference("Early", _): .source(offset(of: "To [the web]"))
    case .url("#same"): .source(offset(of: "The place on the same"))
    default: LinkDestination.web(link)
    }
  }

  static func paginator(_ source: String = source) -> MarkdownPaginator {
    MarkdownPaginator(FlowTests.flow(source)) { page in
      var template = PaginatorTests.template(PaginatorTests.region(200))
      if page == 1 { template.size = CGSize(width: 700, height: 300) }
      return template
    }
  }

  static func write(
    _ paginator: MarkdownPaginator, to url: URL,
    link: @Sendable @escaping (MarkdownLink) -> LinkDestination? = destinations
  ) async throws -> PDFDocument {
    try await paginator.writePDF(
      to: url, info: PDFInfo(title: "书名", author: "Someone", keywords: ["a", "b"]), palette: testTheme.palette,
      image: { _ in nil }, link: link)
    return try #require(PDFDocument(url: url))
  }

  @Test func thePagesTheirSizesAndTheirText() async throws {
    let url = try Self.temporaryFile()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let paginator = Self.paginator()
    let pdf = try await Self.write(paginator, to: url)
    #expect(pdf.pageCount == paginator.pageCount && pdf.pageCount > 3)
    #expect(pdf.page(at: 0)?.bounds(for: .mediaBox).size == CGSize(width: 460, height: 240))
    #expect(pdf.page(at: 1)?.bounds(for: .mediaBox).size == CGSize(width: 700, height: 300))
    let text = try #require(pdf.string)
    #expect(text.contains("First heading") && text.contains("第二节") && text.contains("Paragraph 13"))
    #expect(pdf.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String == "书名")
    #expect(pdf.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String == "Someone")
  }

  @Test func linksGoWhereTheyShould() async throws {
    let url = try Self.temporaryFile()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let paginator = Self.paginator()
    let pdf = try await Self.write(paginator, to: url)
    let first = try #require(try await paginator.page(at: 0))
    let links = try #require(pdf.page(at: 0)).annotations.sorted { $0.bounds.minX < $1.bounds.minX }
    #expect(links.count == 3)
    #expect((links[0].action as? PDFActionURL)?.url == URL(string: "https://example.com/a"))
    let shown = first.links.filter { Self.destinations($0) != nil }.flatMap(\.rects)
    for (link, rect) in zip(links, shown) {
      #expect(abs(link.bounds.minX - rect.minX) < 1 && abs(link.bounds.width - rect.width) < 1)
      #expect(abs(link.bounds.maxY - (first.size.height - rect.minY)) < 1)
    }
    let last = pdf.pageCount - 1
    let expected = [(links[1], last, "The late place"), (links[2], 0, "The place on the same")]
    let back = try #require(pdf.page(at: last)?.annotations.first)
    for (link, index, text) in expected + [(back, 0, "To [the web]")] {
      let destination = try #require(link.destination)
      let target = try #require(destination.page)
      #expect(pdf.index(for: target) == index, "\(text)")
      let page = try #require(try await paginator.page(at: index))
      let line = try #require(page.selectionRects(Self.offset(of: text)..<(Self.offset(of: text) + 3)).first?.rect)
      #expect(abs(destination.point.y - (page.size.height - line.minY)) < 2, "\(text)")
    }
  }

  @Test func aJumpIntoATableLeadsToItsRowAndCell() async throws {
    let rows = (0..<12).map { "| left\($0) | **right\($0)** |" }.joined(separator: "\n")
    let source = "[[Go]]\n\n| a | b |\n|---|---|\n\(rows)"
    let paginator = MarkdownPaginator(FlowTests.flow(source)) { _ in PaginatorTests.template(PaginatorTests.region(200))
    }
    for (text, marker) in [("left2", 0), ("right2", 0), ("right2", 2), ("left11", 0)] {
      let start = (source as NSString).range(of: text).location
      let marks = try await paginator.pdfMarks { _ in .source(start - marker) }
      let index = try #require(marks.firstIndex { !$0.places.isEmpty })
      let page = try #require(try await paginator.page(at: index))
      let shown = page.selectionRects(start..<(start + 1)).first { !$0.isRepeated }
      #expect(marks[index].places.values.first == shown?.rect.origin, "\(text) \(marker)")
    }
  }

  @Test func theLinkClosureDecidesEveryLink() async throws {
    let targets = Mutex([MarkdownLink.Target]())
    let marks = try await Self.paginator().pdfMarks { link in
      targets.withLock { $0.append(link.target) }
      return link.target == .url("notes.md") ? .url(URL(filePath: "/notes.md")) : nil
    }
    #expect(marks.flatMap(\.links).map(\.target) == [.url(URL(filePath: "/notes.md"))])
    #expect(targets.withLock { $0.count } == 5)
    let usual = try await Self.paginator().pdfMarks()
    #expect(usual.flatMap(\.links).map(\.target) == [.url(URL(string: "https://example.com/a")!)])
  }

  @Test(arguments: [
    ("https://a.b", true), ("HTTP://a.b", true), ("mailto:a@b.c", true), ("#place", false), ("file.md", false),
    ("javascript:alert(1)", false), ("file:///etc/hosts", false), ("", false),
  ]) func onlyWebAndMailAddressesAreWrittenByThemselves(_ address: String, _ isWritten: Bool) {
    let link = MarkdownLink(target: .url(address), source: 0..<1, rects: [])
    #expect((LinkDestination.web(link) != nil) == isWritten)
    #expect(
      LinkDestination.web(MarkdownLink(target: .reference(label: "a", target: nil), source: 0..<1, rects: [])) == nil)
  }

  @Test func marksOfSeveralTextsDoNotMeet() async throws {
    let marks = try await Self.paginator().pdfMarks(placePrefix: "one/", link: Self.destinations)
    let places = Set(marks.flatMap(\.places.keys))
    let links = marks.flatMap(\.links).compactMap { link -> String? in
      if case .place(let name) = link.target { name } else { nil }
    }
    #expect(places.count == 3 && Set(links) == places && places.allSatisfy { $0.hasPrefix("one/") })
  }

  @Test func pagesPutTogetherByHandHaveTheMarksAndHeadingsOfAPaginator() async throws {
    let flow = FlowTests.flow(Self.source)
    let paginator = MarkdownPaginator(flow) { page in
      PaginatorTests.template(PaginatorTests.region(page == 0 ? 120 : 200))
    }
    let origin = try #require(paginator.template(0).regions.first).origin
    var pages: [MarkdownPage] = []
    var end = MarkdownPosition.start
    repeat {
      let fragment = flow.fill(PaginatorTests.region(pages.isEmpty ? 120 : 200), from: end, oversized: .force)
      pages.append(
        MarkdownPage(
          index: pages.count + 7, size: paginator.template(0).size,
          parts: [MarkdownPage.Part(origin: origin, fragment: fragment)]))
      end = fragment.end
    } while !(pages.last?.parts[0].fragment.isFinished ?? true)
    let marks = PDFPageMarks.marks(on: pages, placePrefix: "a/", link: Self.destinations)
    let expected = try await paginator.pdfMarks(placePrefix: "a/", link: Self.destinations)
    #expect(marks == expected)
    #expect(Set(marks.flatMap(\.places.keys)).count == 3)
    let headings = try await paginator.headings().map { PagedHeading(heading: $0.heading, page: $0.page + 7) }
    #expect(pages.flatMap(\.headings) == headings && headings.count == 3)
  }

  @Test func theHeadingsOfAPageAskOnlyForTheirOwnReferences() async throws {
    let resources = CountingResources()
    let blocks = (0..<40).flatMap { ["# About [[Label \($0)]]", "Some words below it."] }
    let flow = PageUpdateTests.flow(blocks, resources)
    let pages = try await MarkdownPaginator(flow) { _ in
      PaginatorTests.template(PaginatorTests.region(200))
    }.allPages()
    #expect(pages.count > 3)
    var texts: [String] = []
    for page in pages {
      resources.asked.withLock { $0 = [] }
      let shown = page.headings.map(\.heading.text)
      #expect(Set(shown) == Set(resources.asked.withLock { $0 }.map { "About \($0)" }))
      texts += shown
    }
    #expect(texts == (0..<40).map { "About Label \($0)" })
  }

  @Test func aJumpToAPageLeftOutIsNotWritten() async throws {
    let pages = try await Self.paginator().allPages()
    let marks = PDFPageMarks.marks(on: [pages[0]], link: Self.destinations)
    let targets = try #require(marks.first).links.map(\.target)
    #expect(targets.contains { if case .url = $0 { true } else { false } })
    let names = targets.compactMap { if case .place(let name) = $0 { name } else { nil } }
    #expect(Set(names) == Set(marks[0].places.keys) && names.count == 1)
  }

  @Test func headingsBecomeBookmarks() async throws {
    let url = try Self.temporaryFile()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let paginator = Self.paginator()
    let pdf = try await Self.write(paginator, to: url)
    let headings = try await paginator.headings()
    let root = try #require(pdf.outlineRoot)
    #expect(root.numberOfChildren == 1)
    let first = try #require(root.child(at: 0))
    #expect(first.label == "First heading" && first.numberOfChildren == 2)
    let children = [first.child(at: 0), first.child(at: 1)]
    #expect(children.map { $0?.label } == ["A deep heading", "第二节 of the text"])
    let pages = ([first] + children).map { $0?.destination?.page.map(pdf.index) }
    #expect(pages == headings.map(\.page))
  }

  @Test func bookmarksUnderTheNearestHigherHeading() {
    let headings = [2, 1, 3, 2, 4, 1].enumerated().map { i, level in
      PagedHeading(heading: MarkdownHeading(level: level, text: "\(i)", source: 0..<1), page: i)
    }
    func shape(_ bookmarks: [PDFBookmark]) -> String {
      bookmarks.map { $0.title + ($0.children.isEmpty ? "" : "(\(shape($0.children)))") }.joined(separator: " ")
    }
    #expect(shape(PDFBookmark.tree(of: headings)) == "0 1(2 3(4)) 5")
  }

  @Test func theFileIsReplacedOnlyByAWholeOne() async throws {
    let url = try Self.temporaryFile()
    let folder = url.deletingLastPathComponent()
    defer { try? FileManager.default.removeItem(at: folder) }
    try Data("before".utf8).write(to: url)
    let paginator = Self.paginator(Self.source + "\n\n![](wide.png)")
    let drawing = Mutex<Task<Void, Error>?>(nil)
    let writing = Task {
      try await paginator.writePDF(to: url, palette: testTheme.palette) { _ in
        drawing.withLock { $0?.cancel() }
        return nil
      }
    }
    drawing.withLock { $0 = writing }
    let result = await writing.result
    if case .success = result {
      #expect(PDFDocument(url: url) != nil)
    } else {
      #expect(throws: CancellationError.self) { try result.get() }
      #expect(try Data(contentsOf: url) == Data("before".utf8))
    }
    try await paginator.writePDF(to: url, palette: testTheme.palette) { _ in nil }
    #expect(PDFDocument(url: url)?.pageCount == paginator.pageCount)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["book.pdf"])
    await #expect(throws: (any Error).self) {
      try await paginator.writePDF(to: folder.appending(path: "missing/book.pdf"), palette: testTheme.palette) { _ in
        nil
      }
    }
  }

  @Test func aCancelledExportLeavesTheFileAlone() async throws {
    let url = try Self.temporaryFile()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    try Data("before".utf8).write(to: url)
    let paginator = Self.paginator()
    let writing = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      try await paginator.writePDF(to: url, palette: testTheme.palette) { _ in nil }
    }
    await #expect(throws: CancellationError.self) { try await writing.value }
    #expect(try Data(contentsOf: url) == Data("before".utf8))
  }

  @Test(arguments: [testTheme.palette, MarkdownTheme.sample(dark: false).palette])
  func theDrawingIsTheOneOnScreen(_ palette: MarkdownPalette) async throws {
    let url = try Self.temporaryFile()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let source = "# Heading\n\nText and $x^2$.\n\n| a | b |\n|---|---|\n| c | d |\n\n> quote\n\n![](small.png)"
    let diagram = "```mermaid\ngraph LR; A[One]-->B[Two]\n```"
    let paginator = MarkdownPaginator(FlowTests.flow(source + "\n\n" + diagram)) { _ in
      PaginatorTests.template(PaginatorTests.region(420))
    }
    let picture = try #require(
      { () -> CGImage? in
        let ctx = CGContext(
          data: nil, width: 60, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        ctx?.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        ctx?.fill(CGRect(x: 0, y: 20, width: 60, height: 20))
        return ctx?.makeImage()
      }())
    try await paginator.writePDF(to: url, palette: palette) { _ in picture }
    let pdf = try #require(PDFDocument(url: url))
    #expect(pdf.pageCount == 1)
    let page = try #require(try await paginator.page(at: 0))
    let context = { () -> CGContext in
      let ctx = CGContext(
        data: nil, width: Int(page.size.width), height: Int(page.size.height), bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
      ctx.setFillColor(CGColor(gray: 1, alpha: 1))
      ctx.fill(CGRect(origin: .zero, size: page.size))
      return ctx
    }
    let (onScreen, inFile) = (context(), context())
    onScreen.translateBy(x: 0, y: page.size.height)
    onScreen.scaleBy(x: 1, y: -1)
    page.draw(in: onScreen, palette: palette) { _ in picture }
    inFile.drawPDFPage(try #require(pdf.page(at: 0)?.pageRef))
    let darkness = { (ctx: CGContext) -> [Double] in
      let bytes = ctx.data!.assumingMemoryBound(to: UInt8.self)
      let (across, down) = (ctx.width / 20, ctx.height / 20)
      return (0..<(across * down)).map { cell in
        var sum = 0.0
        for y in 0..<20 {
          for x in 0..<20 {
            sum += Double(255 - bytes[(cell / across * 20 + y) * ctx.bytesPerRow + (cell % across * 20 + x) * 4])
          }
        }
        return sum / 400
      }
    }
    let (want, have) = (darkness(onScreen), darkness(inFile))
    #expect(want.max()! > 10)
    #expect(zip(want, have).allSatisfy { abs($0 - $1) < 12 }, "\(zip(want, have).map { abs($0 - $1) }.max()!)")
  }
}
