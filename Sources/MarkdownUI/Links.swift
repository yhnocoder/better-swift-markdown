import CoreGraphics
import Foundation

public struct MarkdownLink: Sendable, Hashable {
  public enum Target: Sendable, Hashable {
    case url(String)
    case reference(label: String, target: String?)
  }
  public var target: Target
  public var source: Range<Int>
  public var rects: [CGRect]

  public init(target: Target, source: Range<Int>, rects: [CGRect]) {
    self.target = target
    self.source = source
    self.rects = rects
  }
}

extension MarkdownFragment {
  public var links: [MarkdownLink] {
    var out: [MarkdownLink] = []
    items.forEach(in: LocalSpace()) { item, space in
      guard case .text(let text) = item else { return }
      let targets =
        text.display.links.map { ($0.0, MarkdownLink.Target.url($0.1)) }
        + text.display.refs.map { ($0.0, .reference(label: $0.1, target: $0.2)) }
      for (shown, target) in targets.sorted(by: { $0.0.location < $1.0.location }) where shown.length > 0 {
        let rects = text.rects(showing: shown).map(space.toOuter)
        guard !rects.isEmpty else { continue }
        let source = text.display.toSource[shown.location]..<text.display.sourceEnds[NSMaxRange(shown) - 1]
        if !space.isRepeated, let i = out.firstIndex(where: { $0.source == source && $0.target == target }) {
          out[i].rects += rects
        } else {
          out.append(MarkdownLink(target: target, source: source, rects: rects))
        }
      }
    }
    return out
  }
}

extension TextBlock {
  fileprivate func rects(showing shown: NSRange) -> [CGRect] {
    lines.enumerated().compactMap { index, line in
      let visible = NSRange(location: line.range.location, length: lineEnd(index) - line.range.location)
      let part = NSIntersectionRange(shown, visible)
      guard part.length > 0 else { return nil }
      let ends = [line.painted.x(at: part.location), line.painted.x(at: NSMaxRange(part))]
      return CGRect(
        x: line.origin.x + min(ends[0], ends[1]), y: line.top, width: abs(ends[1] - ends[0]), height: line.height)
    }
  }
}
