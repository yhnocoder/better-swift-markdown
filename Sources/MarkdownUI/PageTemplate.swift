import CoreGraphics

public struct PageMargins: Sendable, Hashable, Codable {
  public struct Sides: Sendable, Hashable, Codable {
    public var left: CGFloat
    public var right: CGFloat

    public init(left: CGFloat, right: CGFloat) {
      self.left = left
      self.right = right
    }
  }

  public var top: CGFloat
  public var bottom: CGFloat
  public var firstPage: Sides
  public var secondPage: Sides

  public init(top: CGFloat, bottom: CGFloat, firstPage: Sides, secondPage: Sides) {
    self.top = top
    self.bottom = bottom
    self.firstPage = firstPage
    self.secondPage = secondPage
  }

  public static func same(top: CGFloat, bottom: CGFloat, left: CGFloat, right: CGFloat) -> PageMargins {
    let sides = Sides(left: left, right: right)
    return PageMargins(top: top, bottom: bottom, firstPage: sides, secondPage: sides)
  }

  public static func facing(
    top: CGFloat, bottom: CGFloat, inside: CGFloat, outside: CGFloat, firstPageIsRight: Bool = true
  ) -> PageMargins {
    let rightHand = Sides(left: inside, right: outside)
    let leftHand = Sides(left: outside, right: inside)
    return PageMargins(
      top: top, bottom: bottom, firstPage: firstPageIsRight ? rightHand : leftHand,
      secondPage: firstPageIsRight ? leftHand : rightHand)
  }

  public func sides(ofPage index: Int) -> Sides { index.isMultiple(of: 2) ? firstPage : secondPage }
}

public struct PlacedRegion: Sendable, Hashable, Codable {
  public var origin: CGPoint
  public var region: MarkdownRegion

  public init(origin: CGPoint, region: MarkdownRegion) {
    self.origin = origin
    self.region = region
  }
}

public struct PageTemplate: Sendable, Hashable, Codable {
  public var size: CGSize
  public var regions: [PlacedRegion]

  public init(size: CGSize, regions: [PlacedRegion]) {
    self.size = size
    self.regions = regions
  }

  public init(size: CGSize, margins: PageMargins, page index: Int, columns: Int = 1, gap: CGFloat = 0) {
    let sides = margins.sides(ofPage: index)
    let region = MarkdownRegion(
      width: size.width - sides.left - sides.right, height: size.height - margins.top - margins.bottom,
      columns: columns, gap: gap)
    self.init(size: size, regions: [PlacedRegion(origin: CGPoint(x: sides.left, y: margins.top), region: region)])
  }

  var usableRegions: [PlacedRegion] { regions.filter { !$0.region.columns.isEmpty } }
}
