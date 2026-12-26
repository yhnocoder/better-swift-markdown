import CoreGraphics

struct LocalSpace: Hashable {
  var origin = CGPoint.zero
  var scale: CGFloat = 1
  var isRepeated = false

  func toOuter(_ p: CGPoint) -> CGPoint { CGPoint(x: origin.x + scale * p.x, y: origin.y + scale * p.y) }

  func toInner(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - origin.x) / scale, y: (p.y - origin.y) / scale) }

  func toOuter(_ r: CGRect) -> CGRect {
    CGRect(origin: toOuter(r.origin), size: CGSize(width: r.width * scale, height: r.height * scale))
  }

  func toInner(_ r: CGRect) -> CGRect {
    CGRect(origin: toInner(r.origin), size: CGSize(width: r.width / scale, height: r.height / scale))
  }

  func holding(_ inner: LocalSpace) -> LocalSpace {
    LocalSpace(
      origin: toOuter(inner.origin), scale: scale * inner.scale, isRepeated: isRepeated || inner.isRepeated)
  }
}

extension [Item] {
  func forEach(in space: LocalSpace, _ body: (Item, LocalSpace) -> Void) {
    for item in self {
      switch item {
      case .clip(_, let inner): inner.forEach(in: space, body)
      case .group(let local, let inner): inner.forEach(in: space.holding(local), body)
      default: body(item, space)
      }
    }
  }
}
