import CoreGraphics
import Foundation

extension MarkdownPaginator {
  public func pdfMarks(
    placePrefix: String = "", link: @Sendable @escaping (MarkdownLink) -> LinkDestination? = LinkDestination.web
  ) async throws -> [PDFPageMarks] {
    try await layoutAll()
    let count = pagesLaidOut
    var marks = Array(repeating: PDFPageMarks(), count: count)
    var offsets = Set<Int>()
    for index in 0..<count {
      let links = try await read(page: index) { page in
        page.links.compactMap { found in link(found).map { (found.rects, $0) } }
      }
      for (rects, destination) in links ?? [] {
        let target: PDFPageMarks.Target
        switch destination {
        case .url(let url): target = .url(url)
        case .source(let offset):
          offsets.insert(offset)
          target = .place(Self.name(of: offset, placePrefix))
        }
        marks[index].links += rects.map { PDFPageMarks.Link(rect: $0, target: target) }
      }
    }
    for offset in offsets.sorted() {
      guard let index = try await page(containing: offset) else { continue }
      marks[index].places[Self.name(of: offset, placePrefix)] = try await read(page: index) { $0.place(of: offset) }
    }
    return marks
  }

  private static func name(of offset: Int, _ prefix: String) -> String { "\(prefix)source-\(offset)" }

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
