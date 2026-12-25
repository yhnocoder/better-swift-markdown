import CoreText

struct TabStops {
  private let places: [CGFloat]

  static let systemDefault = TabStops(of: CTParagraphStyleCreate(nil, 0))

  private init(of style: CTParagraphStyle) {
    places = withExtendedLifetime(style) {
      var tabs: Unmanaged<CFArray>?
      CTParagraphStyleGetValueForSpecifier(style, .tabStops, MemoryLayout<Unmanaged<CFArray>?>.size, &tabs)
      let found = tabs?.takeUnretainedValue() as? [CTTextTab] ?? []
      return found.map { CGFloat(CTTextTabGetLocation($0)) }
    }
  }

  func end(ofTabAt x: CGFloat, letterSpacing: CGFloat) -> CGFloat {
    places.first { $0 > x } ?? x + letterSpacing
  }
}
