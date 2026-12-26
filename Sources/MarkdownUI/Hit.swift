import CoreGraphics
import Foundation

extension MarkdownLayout {
  /// Where a point lands: a link, a reference, a task box, an image, or the source offset of the nearest character
  public func hit(_ point: CGPoint) -> MarkdownHit { laid.items.hit(point, firstTask: 0) }
}

extension [Item] {
  private static let taskBoxSlop: CGFloat = 3

  func hit(_ point: CGPoint, firstTask: Int) -> MarkdownHit {
    var picked: MarkdownHit?
    var task = firstTask
    var nearest: (text: TextBlock, line: TextBlock.Line, point: CGPoint, distance: CGFloat)?
    forEach(in: LocalSpace()) { item, space in
      let p = space.toInner(point)
      switch item {
      case .image(let slot) where slot.frame.contains(p):
        picked = picked ?? .image(src: slot.src, nth: slot.nth)
      case .checkbox(let r, _, _):
        if r.insetBy(dx: -Self.taskBoxSlop, dy: -Self.taskBoxSlop).contains(p) { picked = picked ?? .task(nth: task) }
        task += 1
      case .text(let t):
        for l in t.lines {
          let distance = t.distance(from: p, toLine: l) * space.scale
          if distance < nearest?.distance ?? .infinity { nearest = (t, l, p, distance) }
        }
      default: break
      }
    }
    return picked ?? nearest.map { $0.text.hit($0.point, in: $0.line) } ?? .text(offset: 0)
  }
}

extension TextBlock {
  func hit(_ point: CGPoint, in line: Line) -> MarkdownHit {
    if let character = character(under: point.x, in: line)?.location {
      if let link = display.links.first(where: { NSLocationInRange(character, $0.0) }) { return .link(url: link.1) }
      if let ref = display.refs.first(where: { NSLocationInRange(character, $0.0) }) {
        return .ref(label: ref.1, target: ref.2)
      }
    }
    let nearest = line.painted.index(at: point.x - line.origin.x) ?? line.range.location
    let index = min(max(nearest, line.range.location), NSMaxRange(line.range))
    return .text(offset: index < display.toSource.count ? display.toSource[index] : display.endSource)
  }
}
