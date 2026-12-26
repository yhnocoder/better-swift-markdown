import CoreGraphics
import CoreText
import Foundation
import MarkdownCore

public final class MarkdownFragment: @unchecked Sendable {
  public struct Line: Sendable, Hashable {
    public let source: Range<Int>
    public let block: Int
    public let column: Int?
    public let frame: CGRect
    public let baseline: CGFloat?
    public let isBodyLine: Bool
    public let isRepeated: Bool
    let isDrawnWhole: Bool
    let isFormula: Bool
  }

  public struct BlockFrame: Sendable, Hashable {
    public let block: Int
    public let column: Int?
    public let frame: CGRect
  }

  public let usedHeight: CGFloat
  public let bodyLineCount: Int
  public let start: MarkdownPosition
  public let end: MarkdownPosition
  public let endReason: EndReason
  public let relaxed: [RelaxedRule]
  public let forced: [OversizedItem]
  public let waitingFloats: [OversizedItem]
  public let lines: [Line]
  public let blockFrames: [BlockFrame]
  public let columnFrames: [CGRect]
  public let images: [MarkdownImageSlot]
  let region: MarkdownRegion
  let following: MarkdownRegion
  let stacks: [BuiltStack]
  let flow: MarkdownFlow
  var items: [Item] { stacks.map(\.item) }

  public var isEmpty: Bool { stacks.isEmpty }
  var floats: [Int] { stacks.filter { !$0.isText }.flatMap(\.blocks).map(\.block) }
  var hasText: Bool { stacks.contains(where: \.isText) }
  public var isFinished: Bool { endReason == .finished }

  init(
    _ flow: MarkdownFlow, _ region: MarkdownRegion, _ following: MarkdownRegion, from start: MarkdownPosition,
    _ state: FillState, usedHeight: CGFloat, endReason: EndReason, waiting: [OversizedItem] = []
  ) {
    self.flow = flow
    self.region = region
    self.following = following
    self.start = start
    self.usedHeight = usedHeight
    self.endReason = endReason
    end = MarkdownPosition(text: state.cursor, pending: state.pending, placedAhead: state.placedAhead)
    relaxed = state.relaxed
    forced = state.forced
    waitingFloats = waiting
    let built = state.stacks.map(BuiltStack.init)
    stacks = built
    lines = built.flatMap(\.lines)
    blockFrames = built.flatMap(\.blocks)
    bodyLineCount = lines.filter(\.isBodyLine).count
    images = built.map(\.item).imageSlots
    columnFrames = region.columns.indices.map { i in
      let parts = built.filter { $0.column == i }.map(\.frame)
      let column = region.columns[i]
      return parts.isEmpty
        ? CGRect(x: column.x, y: 0, width: column.width, height: 0) : parts.reduce(.null) { $0.union($1) }
    }
  }

  public var sourceRange: Range<Int>? {
    let shown = lines.filter { !$0.isRepeated }.map(\.source)
    guard let first = shown.map(\.lowerBound).min(), let last = shown.map(\.upperBound).max() else { return nil }
    return first..<last
  }

  public func draw(
    in ctx: CGContext, clip: CGRect, palette: MarkdownPalette, image: (MarkdownImageSlot) -> CGImage?
  ) {
    LayoutPainter(typography: flow.typography, inks: InkColors(palette), mathTextFont: flow.mathTextFont)
      .paint(items, in: ctx, clip: clip, image: image)
  }

  var firstTask: Int {
    let cursor = start.text
    guard cursor.block < flow.count, !cursor.isAtBlockStart else { return flow.tasks(before: cursor.block) }
    let covers = flow.block(cursor.block).leaves.covers
    return flow.tasks(before: cursor.block)
      + covers.filter { cover in
        guard case .listItem(.checkbox, _) = cover.kind else { return false }
        return cover.leaves.lowerBound < cursor.leaf
          || (cover.leaves.lowerBound == cursor.leaf && cursor.position != nil)
      }.count
  }
}

extension [Item] {
  var imageSlots: [MarkdownImageSlot] {
    var slots: [MarkdownImageSlot] = []
    forEach(in: LocalSpace()) { item, space in
      guard case .image(var slot) = item else { return }
      slot.frame = space.toOuter(slot.frame)
      slots.append(slot)
    }
    return slots
  }
}

struct BuiltStack {
  let item: Item
  let lines: [MarkdownFragment.Line]
  let blocks: [MarkdownFragment.BlockFrame]
  let column: Int?
  let frame: CGRect
  let rows: [FlowRow]
  let isText: Bool

  func distance(down y: CGFloat) -> CGFloat { max(frame.minY - y, y - frame.maxY, 0) }

  var taskCount: Int {
    var count = 0
    [item].forEach(in: LocalSpace()) { item, _ in if case .checkbox = item { count += 1 } }
    return count
  }

  init(_ stack: PlacedStack) {
    var placer = RowPlacer(width: .limited(stack.width), at: 0)
    var lines: [MarkdownFragment.Line] = []
    var blocks: [MarkdownFragment.BlockFrame] = []
    let place = { (y: CGFloat, height: CGFloat) in
      CGRect(x: stack.origin.x, y: stack.origin.y + y, width: stack.width, height: height)
    }
    var blockTop: CGFloat = 0
    for (i, row) in stack.rows.enumerated() {
      if i > 0 {
        placer.leave(row.gap)
        if row.separatesTableRow, let table = row.table { placer.separate(table.1, x: row.left) }
      }
      if i == 0 || row.start.block != stack.rows[i - 1].start.block { blockTop = placer.outerBottom + row.skip }
      placer.leave(row.skip / (row.opening.isEmpty && i > 0 ? row.scale : 1))
      for cover in row.continuing { placer.open(cover, row.table(of: cover), isCut: true) }
      if let header = row.repeatedHeader, let table = row.table {
        let top = placer.outerBottom
        placer.place(header)
        lines.append(
          MarkdownFragment.Line(
            source: row.source, block: row.start.block, column: stack.column,
            frame: place(top, placer.outerBottom - top), baseline: nil, isBodyLine: false, isRepeated: true,
            isDrawnWhole: false, isFormula: false))
        placer.leave(BlockLeaves.tableLine)
        placer.separate(table.1, x: row.left)
      }
      for cover in row.opening { placer.open(cover, row.table(of: cover), markerShift: row.row.shift) }
      placer.leave(row.row.spaceAbove)
      let top = placer.outerBottom
      var whole = row.row
      whole.spaceAbove = 0
      placer.place(whole)
      lines.append(
        MarkdownFragment.Line(
          source: row.source, block: row.start.block, column: stack.column,
          frame: row.frame(from: top, to: placer.outerBottom, in: stack),
          baseline: row.row.line.map { stack.origin.y + top + ($0.line.origin.y - $0.line.top) * row.scale },
          isBodyLine: stack.isText && row.countsAsBodyLine, isRepeated: false,
          isDrawnWhole: row.isDrawnWhole, isFormula: row.isFormula))
      for _ in 0..<row.closing { placer.close() }
      if i == stack.rows.count - 1 {
        for _ in 0..<row.stillOpen { placer.close(isCut: true) }
      }
      if i == stack.rows.count - 1 || stack.rows[i + 1].start.block != row.start.block {
        blocks.append(
          MarkdownFragment.BlockFrame(
            block: row.start.block, column: stack.column, frame: place(blockTop, placer.outerBottom - blockTop)))
      }
    }
    item = .group(LocalSpace(origin: stack.origin), placer.finished().items)
    self.lines = lines
    self.blocks = blocks
    column = stack.column
    rows = stack.rows
    isText = stack.isText
    frame = place(0, stack.height)
  }
}

extension FlowRow {
  fileprivate func frame(from top: CGFloat, to bottom: CGFloat, in stack: PlacedStack) -> CGRect {
    let drawn: CGRect =
      if let table {
        CGRect(x: left, y: 0, width: table.1.total * table.1.scale, height: 0)
      } else {
        row.content.reduce(.null) { $0.union($1.horizontalExtent) }
      }
    let extent = drawn.isNull ? CGRect(x: 0, y: 0, width: stack.width, height: 0) : drawn
    return CGRect(
      x: stack.origin.x + extent.minX, y: stack.origin.y + top, width: extent.width, height: bottom - top)
  }

  fileprivate func table(of cover: Cover) -> (PreparedTable, SetTable)? {
    if case .table = cover.kind { table } else { nil }
  }
}

extension Row.Content {
  fileprivate var horizontalExtent: CGRect {
    switch self {
    case .line(_, let line):
      let trailing = CGFloat(CTLineGetTrailingWhitespaceWidth(line.line))
      return CGRect(x: line.origin.x, y: 0, width: max(0, line.painted.width - trailing), height: 0)
    case .item(let item):
      let bounds = item.bounds
      return bounds.isNull ? .null : CGRect(x: bounds.minX, y: 0, width: bounds.width, height: 0)
    }
  }
}

extension MarkdownFlow {
  public func fill(
    _ region: MarkdownRegion, from start: MarkdownPosition = .start, following: MarkdownRegion? = nil,
    minimumStartLines: Int = 0, floats: FloatPolicy = .place, oversized: OversizedPolicy = .stop
  ) -> MarkdownFragment {
    RegionFilling(
      flow: FlowReader(self), region: region, following: following ?? region, floats: floats, oversized: oversized
    )
    .fill(from: start, minimumStartLines: minimumStartLines)
  }
}
