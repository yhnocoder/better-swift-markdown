import CoreGraphics

enum RowFit: Hashable {
  case natural
  case split
  case shrunk
  case tooLarge(CGSize)

  init(scale: CGFloat, atLeast minimum: CGFloat, natural size: CGSize) {
    self =
      scale >= 1
      ? .natural
      : scale >= minimum
        ? .shrunk
        : .tooLarge(CGSize(width: size.width * minimum, height: size.height * minimum))
  }

  var rank: Int {
    switch self {
    case .natural: 0
    case .split, .shrunk: 1
    case .tooLarge: 2
    }
  }

  func inCell(padding: CGFloat, ofTable width: CGFloat, scale: CGFloat) -> RowFit {
    guard case .tooLarge(let size) = self else { return self }
    return .tooLarge(CGSize(width: width * scale, height: (size.height + 2 * padding) * scale))
  }

  func worse(_ other: RowFit) -> RowFit {
    if case (.tooLarge(let a), .tooLarge(let b)) = (self, other) {
      return .tooLarge(CGSize(width: max(a.width, b.width), height: max(a.height, b.height)))
    }
    return other.rank > rank ? other : self
  }
}

struct Fitting: Hashable {
  var height: CGFloat
  var scales: MinimumScales

  func lowered(by used: CGFloat) -> Fitting { Fitting(height: height - used, scales: scales) }

  func scale(of size: CGSize, in width: CGFloat?) -> CGFloat {
    min(1, size.width > 0 ? (width ?? .infinity) / size.width : 1, size.height > 0 ? height / size.height : 1)
  }
}
