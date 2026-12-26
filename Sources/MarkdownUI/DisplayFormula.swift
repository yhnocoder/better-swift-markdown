import CoreGraphics

struct DisplayFormula {
  let latex: String
  let typesetter: MathTypesetter
  let preamble: String
  private(set) var picture: MathPicture
  let tag: MathPicture?

  func fitted(inEms width: Double) -> DisplayFormula {
    let room = widthLeftByTag(of: width)
    guard picture.width > room, room > 0,
      case .ok(let broken) = typesetter.typeset(latex, display: true, preamble: preamble, lineWidthEms: room),
      broken.width < picture.width
    else { return self }
    var out = self
    out.picture = broken
    return out
  }

  func widthLeftByTag(of width: Double) -> Double {
    tag.map { width - $0.width - MathTag.gapBeforeTag } ?? width
  }

  var widthWithTag: Double { picture.width + (tag.map { $0.width + MathTag.gapBeforeTag } ?? 0) }

  var pictureWithTagAttached: MathPicture { tag.map { MathTag.attach($0, to: picture) } ?? picture }
}

struct SizedFormula {
  let formula: DisplayFormula
  let size: CGFloat
  private static let margin: CGFloat = 4

  func atom(in width: CGFloat? = nil) -> AtomBox {
    let picture = (width.map { formula.fitted(inEms: Double($0 / size)) } ?? formula).pictureWithTagAttached
    let atom = AtomBox(math: picture, size: size, margin: Self.margin)
    atom.center = true
    return atom
  }
}

extension AtomBox {
  convenience init(math picture: MathPicture, size: CGFloat, margin: CGFloat = 0) {
    self.init(
      .math(picture, size: size), width: CGFloat(picture.width) * size,
      ascent: CGFloat(picture.baseline) * size + margin,
      descent: CGFloat(picture.height - picture.baseline) * size + margin)
  }
}
