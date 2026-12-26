import CoreGraphics
import Foundation

public enum LinkDestination: Sendable, Hashable {
  case url(URL)
  case source(Int)

  public static func web(_ link: MarkdownLink) -> LinkDestination? {
    guard case .url(let address) = link.target, let url = URL(string: address),
      let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme)
    else { return nil }
    return .url(url)
  }
}

public struct PDFBookmark: Sendable, Hashable {
  public var title: String
  public var page: Int
  public var children: [PDFBookmark]

  public init(title: String, page: Int, children: [PDFBookmark] = []) {
    self.title = title
    self.page = page
    self.children = children
  }

  public static func tree(of headings: [PagedHeading]) -> [PDFBookmark] {
    var rest = headings[...]
    return tree(of: &rest, below: 0)
  }

  private static func tree(of rest: inout ArraySlice<PagedHeading>, below level: Int) -> [PDFBookmark] {
    var out: [PDFBookmark] = []
    while let next = rest.first, next.heading.level > level {
      rest.removeFirst()
      out.append(
        PDFBookmark(title: next.heading.text, page: next.page, children: tree(of: &rest, below: next.heading.level)))
    }
    return out
  }

  fileprivate var outline: [CFString: Any] {
    var out: [CFString: Any] = [kCGPDFOutlineTitle: title, kCGPDFOutlineDestination: page + 1]
    if !children.isEmpty { out[kCGPDFOutlineChildren] = children.map(\.outline) }
    return out
  }
}

public struct PDFInfo: Sendable, Hashable {
  public var title: String?
  public var author: String?
  public var subject: String?
  public var keywords: [String]
  public var creator: String?

  public init(
    title: String? = nil, author: String? = nil, subject: String? = nil, keywords: [String] = [], creator: String? = nil
  ) {
    self.title = title
    self.author = author
    self.subject = subject
    self.keywords = keywords
    self.creator = creator
  }

  var auxiliaryInfo: CFDictionary {
    var out: [CFString: Any] = [:]
    out[kCGPDFContextTitle] = title
    out[kCGPDFContextAuthor] = author
    out[kCGPDFContextSubject] = subject
    out[kCGPDFContextCreator] = creator
    if !keywords.isEmpty { out[kCGPDFContextKeywords] = keywords }
    return out as CFDictionary
  }
}

public struct PDFPageMarks: Sendable, Hashable {
  public enum Target: Sendable, Hashable {
    case url(URL)
    case place(String)
  }

  public struct Link: Sendable, Hashable {
    public var rect: CGRect
    public var target: Target

    public init(rect: CGRect, target: Target) {
      self.rect = rect
      self.target = target
    }
  }

  public var links: [Link] = []
  public var places: [String: CGPoint] = [:]

  public init() {}
}

extension CGContext {
  public func addPDFMarks(_ marks: PDFPageMarks) {
    for link in marks.links {
      let rect = link.rect.applying(ctm)
      switch link.target {
      case .url(let url): setURL(url as CFURL, for: rect)
      case .place(let name): setDestination(name as CFString, for: rect)
      }
    }
    for (name, point) in marks.places { addDestination(name as CFString, at: point.applying(ctm)) }
  }

  public func setPDFBookmarks(_ bookmarks: [PDFBookmark]) {
    guard !bookmarks.isEmpty else { return }
    CGPDFContextSetOutline(self, [kCGPDFOutlineChildren: bookmarks.map(\.outline)] as CFDictionary)
  }

  func drawPDFPage(size: CGSize, _ draw: () -> Void) {
    var box = CGRect(origin: .zero, size: size)
    let data = Data(bytes: &box, count: MemoryLayout<CGRect>.size)
    beginPDFPage([kCGPDFContextMediaBox: data] as CFDictionary)
    saveGState()
    translateBy(x: 0, y: size.height)
    scaleBy(x: 1, y: -1)
    draw()
    restoreGState()
    endPDFPage()
  }
}
