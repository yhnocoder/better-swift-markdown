import CoreGraphics
import Foundation

extension MarkdownPaginator {
  public func pdfMarks(
    placePrefix: String = "", link: @Sendable @escaping (MarkdownLink) -> LinkDestination? = LinkDestination.web
  ) async throws -> [PDFPageMarks] {
    try await layoutAll()
    var marks = LinkMarks(placePrefix: placePrefix, link: link)
    for index in 0..<pagesLaidOut { marks.addPage(try await read(page: index) { $0.links } ?? []) }
    for offset in marks.jumps {
      guard let index = try await page(containing: offset) else { continue }
      marks.place(offset, on: index, at: try await read(page: index) { $0.place(of: offset) })
    }
    return marks.pages
  }

  public func writePDF(
    to url: URL, info: PDFInfo = PDFInfo(), palette: MarkdownPalette, bookmarks: Bool = true,
    image: @Sendable @escaping (MarkdownImageSlot) -> CGImage?,
    link: @Sendable @escaping (MarkdownLink) -> LinkDestination? = LinkDestination.web
  ) async throws {
    let marks = try await pdfMarks(link: link)
    let outline = bookmarks ? PDFBookmark.tree(of: try await headings()) : []
    let file = try PDFFile(replacing: url, info: info)
    for index in marks.indices {
      _ = try await read(page: index) { page in
        file.context.drawPDFPage(size: page.size) {
          page.draw(in: file.context, palette: palette, image: image)
          file.context.addPDFMarks(marks[index])
        }
      }
    }
    try await queue.run { _ in
      file.context.setPDFBookmarks(outline)
      try file.finish()
    }
  }
}

extension PDFPageMarks {
  public static func marks(
    on pages: [MarkdownPage], placePrefix: String = "", link: (MarkdownLink) -> LinkDestination? = LinkDestination.web
  ) -> [PDFPageMarks] {
    withoutActuallyEscaping(link) { link in
      var marks = LinkMarks(placePrefix: placePrefix, link: link)
      for page in pages { marks.addPage(page.links) }
      for offset in marks.jumps {
        guard let i = pages.firstIndex(where: { $0.parts.contains { $0.fragment.shows(offset) } }) else { continue }
        marks.place(offset, on: i, at: pages[i].place(of: offset))
      }
      return marks.pages
    }
  }
}

private struct LinkMarks {
  let placePrefix: String
  let link: (MarkdownLink) -> LinkDestination?
  private var found: [PDFPageMarks] = []
  private var offsets = Set<Int>()

  init(placePrefix: String, link: @escaping (MarkdownLink) -> LinkDestination?) {
    self.placePrefix = placePrefix
    self.link = link
  }

  var jumps: [Int] { offsets.sorted() }

  var pages: [PDFPageMarks] {
    let places = Set(found.flatMap(\.places.keys))
    return found.map { page in
      var page = page
      page.links.removeAll { if case .place(let name) = $0.target { !places.contains(name) } else { false } }
      return page
    }
  }

  mutating func addPage(_ links: [MarkdownLink]) {
    var page = PDFPageMarks()
    for shown in links {
      let target: PDFPageMarks.Target
      switch link(shown) {
      case .url(let url): target = .url(url)
      case .source(let offset):
        offsets.insert(offset)
        target = .place(name(of: offset))
      case nil: continue
      }
      page.links += shown.rects.map { PDFPageMarks.Link(rect: $0, target: target) }
    }
    found.append(page)
  }

  mutating func place(_ offset: Int, on page: Int, at point: CGPoint?) {
    found[page].places[name(of: offset)] = point
  }

  private func name(of offset: Int) -> String { "\(placePrefix)source-\(offset)" }
}

extension MarkdownPage {
  func place(of offset: Int) -> CGPoint {
    if let shown = parts.first?.fragment.flow.shownOffset(near: offset),
      let text = selectionRects(shown..<(shown + 1)).first(where: { !$0.isRepeated })
    {
      return text.rect.origin
    }
    let lines = parts.flatMap { part in
      part.fragment.lines.filter { !$0.isRepeated }.map { (source: $0.source, frame: part.toPage($0.frame)) }
    }
    let line = lines.first { $0.source.contains(offset) } ?? lines.first { $0.source.upperBound >= offset }
    return line?.frame.origin ?? parts.first?.origin ?? .zero
  }
}

private final class PDFFile: @unchecked Sendable {
  let context: CGContext
  private let destination: URL
  private let folder: URL
  private var written: URL { folder.appending(path: destination.lastPathComponent) }

  init(replacing destination: URL, info: PDFInfo) throws {
    self.destination = destination
    folder = try FileManager.default.url(
      for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true)
    let file = folder.appending(path: destination.lastPathComponent)
    guard let context = CGContext(file as CFURL, mediaBox: nil, info.auxiliaryInfo) else {
      try? FileManager.default.removeItem(at: folder)
      throw CocoaError(.fileWriteUnknown, userInfo: [NSURLErrorKey: destination])
    }
    self.context = context
  }

  func finish() throws {
    context.closePDF()
    _ = try FileManager.default.replaceItemAt(destination, withItemAt: written)
  }

  deinit { try? FileManager.default.removeItem(at: folder) }
}
