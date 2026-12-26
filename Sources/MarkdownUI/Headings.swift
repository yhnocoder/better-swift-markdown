import MarkdownCore

public struct MarkdownHeading: Sendable, Hashable {
  public var level: Int
  public var text: String
  public var source: Range<Int>

  public init(level: Int, text: String, source: Range<Int>) {
    self.level = level
    self.text = text
    self.source = source
  }
}

extension MarkdownFlow {
  public var headings: [MarkdownHeading] { document.blocks.compactMap(heading) }

  func heading(_ block: MDBlock) -> MarkdownHeading? {
    guard case .heading(let level) = block.kind else { return nil }
    let text = block.plainText { label, target in
      switch resources.ref(label: label, target: target) {
      case .found(let title, _): title
      case .broken(_, let title, _): title
      case nil: label
      }
    }
    return MarkdownHeading(level: level, text: text, source: block.range)
  }
}
