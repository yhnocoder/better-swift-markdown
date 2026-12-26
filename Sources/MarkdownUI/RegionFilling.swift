import CoreGraphics
import Foundation
import TypesetCore

struct PlacedStack {
  var origin: CGPoint
  var width: CGFloat
  var column: Int?
  var rows: [FlowRow]
  var height: CGFloat
  var isText = false
}

struct FillState {
  var cursor: TextCursor
  var pending: [Int]
  var placedAhead: [Int]
  var stacks: [PlacedStack] = []
  var relaxed: [RelaxedRule] = []
  var forced: [OversizedItem] = []
  var figuresAtTop = 0
  var figuresAtBottom = 0
  var linesInFirstColumn = 0

  init(_ start: MarkdownPosition) {
    cursor = start.text
    pending = start.pending
    placedAhead = start.placedAhead
  }

  var lastTextRow: FlowRow? { stacks.last(where: \.isText)?.rows.last }
  var lastTextBlock: Int? { lastTextRow?.start.block }

  mutating func giveUpRun(after row: FlowRow?) {
    guard let row else { return }
    let rule = RelaxedRule(rule: .headingWithBody, source: row.source)
    if !relaxed.contains(rule) { relaxed.append(rule) }
  }

  mutating func addForced(_ item: OversizedItem) {
    guard let i = forced.firstIndex(where: { $0.source == item.source }) else { return forced.append(item) }
    let known = forced[i].neededSize
    forced[i].neededSize = CGSize(
      width: max(known.width, item.neededSize.width), height: max(known.height, item.neededSize.height))
  }

  mutating func pass(from start: TextCursor, placed: Set<Int>, isFloating: (Int) -> Bool) {
    let first = start.isAtBlockStart ? start.block : start.block + 1
    if first < cursor.block {
      for block in first..<cursor.block
      where isFloating(block) && !placed.contains(block) && !placedAhead.contains(block) && !pending.contains(block) {
        pending.append(block)
      }
    }
    pending.removeAll { placed.contains($0) }
    placedAhead.removeAll { $0 < cursor.block }
  }

  func isLike(_ other: FillState) -> Bool {
    cursor == other.cursor && pending == other.pending && placedAhead == other.placedAhead
      && relaxed == other.relaxed && forced == other.forced && figuresAtTop == other.figuresAtTop
      && figuresAtBottom == other.figuresAtBottom
  }
}

struct RegionFilling {
  let flow: MarkdownFlow
  let region: MarkdownRegion
  let following: MarkdownRegion
  let floats: FloatPolicy
  let oversized: OversizedPolicy

  private var isForced: Bool { oversized == .force }
  private var textEnd: TextCursor { TextCursor(block: flow.count) }

  private struct FilledColumn {
    var rows: [FlowRow] = []
    var sides: [SideFigure] = []
    var height: CGFloat = 0
    var cursor: TextCursor
    var end: ColumnRows.End?
    var relaxed: [RelaxedRule] = []
  }

  private enum ColumnResult {
    case filled(FilledColumn)
    case leftTo(Int)
    case oversized(OversizedItem)
  }

  private struct ColumnWork {
    var column: ColumnSpace
    var later: [ColumnSpace]
    var limit: Int
    var elsewhere: Set<Int>
    var sides: [Int] = []
    var keepsBlocksWhole = false
  }

  private func fillColumn(_ work: ColumnWork, from cursor: TextCursor) -> (result: ColumnResult, nextHeight: CGFloat?) {
    let columns = [work.column] + work.later
    var made: [Int: ColumnRows] = [:]
    var nextHeight: CGFloat?
    let attempt = { (index: Int, allowed: KeepRule?) -> (ColumnFilling?, ColumnRows) in
      let column = columns[index]
      let rows =
        made[index]
        ?? ColumnRows(
          flow, from: cursor, in: column, later: Array(columns[(index + 1)...]), limit: work.limit,
          elsewhere: work.elsewhere, sides: work.sides, keepsBlocksWhole: work.keepsBlocksWhole, isForced: isForced)
      made[index] = rows
      let keep = flow.options.keep
      let filler = ColumnFiller(
        height: Double(column.height),
        linesBeforeBreak: column.isLastInRegion ? keep.linesAtRegionBottom : keep.linesAtColumnBottom,
        linesAfterBreak: column.isLastInRegion ? keep.linesAtRegionTop : keep.linesAtColumnTop)
      let attempt = filler.fill(
        givingUp: allowed, rowAt: { rows.row(at: $0, top: CGFloat($1))?.facts },
        linesLeftInParagraph: rows.linesLeftInParagraph)
      if index == 0, let next = attempt.nextHeight { nextHeight = min(nextHeight ?? .infinity, CGFloat(next)) }
      return (attempt.filling, rows)
    }
    for allowed in [nil] + KeepRule.fromFirstToGiveUp.map(Optional.some) {
      for index in columns.indices {
        let (filling, rows) = attempt(index, allowed)
        if rows.rows.isEmpty, let end = rows.end {
          return (.filled(FilledColumn(cursor: end.cursor, end: end.reason)), nextHeight)
        }
        guard let filling else { continue }
        return (index == 0 ? .filled(taken(filling, of: rows)) : .leftTo(index - 1), nextHeight)
      }
      if let item = made[0]?.tooLarge { return (.oversized(item), nextHeight) }
    }
    guard let rows = made[0], let first = rows.rows.first else {
      return (.filled(FilledColumn(cursor: cursor)), nextHeight)
    }
    let height = CGFloat(first.facts.heightAlone)
    let item = OversizedItem(source: first.source, neededSize: CGSize(width: work.column.width, height: height))
    guard isForced else { return (.oversized(item), nextHeight) }
    if let roomier = work.later.firstIndex(where: { $0.height > work.column.height }) {
      return (.leftTo(roomier), nextHeight)
    }
    var forced = first
    forced.isForced = true
    return (
      .filled(FilledColumn(rows: [forced], height: height, cursor: first.next, end: nil)), nextHeight
    )
  }

  private func taken(_ filling: ColumnFilling, of made: ColumnRows) -> FilledColumn {
    let rows = Array(made.rows.prefix(filling.rowCount))
    let sides = made.sides.filter { $0.firstRow < rows.count }
    let last = rows[rows.count - 1]
    return FilledColumn(
      rows: rows, sides: sides,
      height: sides.reduce(CGFloat(filling.height)) { max($0, $1.origin.y + $1.figure.size.height) },
      cursor: filling.holdsEveryRow ? made.end?.cursor ?? last.next : last.next,
      end: filling.holdsEveryRow ? made.end?.reason : nil,
      relaxed: filling.brokenRules.map { RelaxedRule(rule: .init($0), source: last.source) })
  }

  private struct Figures {
    struct Placed {
      let block: Int
      let figure: SetFigure
      let y: CGFloat
      var isForced = false
      var end: CGFloat { y + figure.size.height }
    }
    var top: [Placed] = []
    var bottom: [Placed] = []
    var gapBelowTop: CGFloat = 0
    var nextHeight: CGFloat?
    var isEmpty: Bool { top.isEmpty && bottom.isEmpty }
    var above: CGFloat { top.last.map { $0.end + gapBelowTop } ?? 0 }
    var below: CGFloat { bottom.last?.end ?? 0 }
  }

  private func span(of block: Int) -> Span { flow.rules[block].span }

  private func candidates(_ state: FillState, spanning: Span, limit: Int) -> [Int] {
    if floats == .deferred, state.cursor != textEnd { return [] }
    var out = state.pending.filter { span(of: $0) == spanning }
    let first = state.cursor.block
    for block in first..<max(first, min(limit, first + flow.greatestLead + 1)) {
      let rule = flow.rules[block]
      if block > first, rule.breakBefore == .region || (rule.breakBefore == .column && spanning == .column) { break }
      let lead: Int
      switch flow.placement(of: block) {
      case .top(let most), .bottom(let most): lead = most
      case .inline, .wrap: continue
      }
      let isPassed = block == first && !state.cursor.isAtBlockStart
      if !isPassed, block - first <= lead, rule.span == spanning, !state.placedAhead.contains(block) {
        out.append(block)
      }
    }
    return out
  }

  private func figures(
    _ state: FillState, spanning: Span, column: ColumnSpace, later: [ColumnSpace], limit: Int
  ) -> Figures {
    var out = Figures()
    let isTextDone = state.cursor == textEnd
    let most = max(isTextDone ? 1 : 0, flow.options.floatsPerRegion ?? .max)
    for block in candidates(state, spanning: spanning, limit: limit) {
      let placement = flow.placement(of: block)
      if case .wrap(_, let width, let spacing) = placement, !isTextDone,
        flow.hasRoom(beside: width, spacing, in: column.width)
      {
        continue
      }
      let isForcedIn = isForced && isTextDone && state.stacks.isEmpty && out.isEmpty && !canEverFit(block)
      let isAtBottom = if case .bottom = placement { !isForcedIn } else { false }
      let placed = isAtBottom ? state.figuresAtBottom + out.bottom.count : state.figuresAtTop + out.top.count
      let figure = flow.figure(block, in: column.size)
      let isBetterLater = later.contains {
        guard $0.size != column.size else { return false }
        let there = flow.figure(block, in: $0.size)
        return there.fit.rank < figure.fit.rank && $0.holds(height: there.size.height)
      }
      guard placed < most, isForced || figure.fit.rank < 2, !isBetterLater else { continue }
      let gapToText = isTextDone ? 0 : flow.gap(after: block, before: state.cursor.block)
      let previous = isAtBottom ? out.bottom.last : out.top.last
      let start = previous.map { $0.end + flow.gap(after: $0.block, before: block) }
      let y =
        isAtBottom
        ? start ?? gapToText : column.clearTop(from: start ?? 0, height: figure.size.height)
      let here = Figures.Placed(block: block, figure: figure, y: y, isForced: isForcedIn)
      let needed =
        isAtBottom
        ? column.heightNeeded(below: out.above, forFoot: here.end)
        : column.heightNeeded(below: here.end, forFoot: out.below)
      guard isForcedIn || needed <= column.height + ColumnFiller.tolerance else {
        out.nextHeight = min(out.nextHeight ?? .infinity, needed)
        continue
      }
      if isAtBottom {
        out.bottom.append(here)
      } else {
        out.top.append(here)
        out.gapBelowTop = gapToText
      }
    }
    return out
  }

  private func stack(_ figure: SetFigure, at origin: CGPoint, column: Int?) -> PlacedStack {
    PlacedStack(origin: origin, width: figure.size.width, column: column, rows: figure.rows, height: figure.size.height)
  }

  private func take(_ figures: Figures, in column: ColumnSpace, index: Int?, into state: inout FillState) {
    for placed in figures.top + figures.bottom {
      let block = placed.block
      if case .tooLarge(let size) = placed.figure.fit {
        state.addForced(OversizedItem(source: flow.document.blocks[block].range, neededSize: size))
      } else if placed.isForced {
        let size = CGSize(width: placed.figure.size.width, height: placed.end)
        state.addForced(OversizedItem(source: flow.document.blocks[block].range, neededSize: size))
      }
      if state.pending.contains(block) {
        state.pending.removeAll { $0 == block }
      } else {
        state.placedAhead.append(block)
      }
    }
    for placed in figures.top {
      state.stacks.append(stack(placed.figure, at: CGPoint(x: column.x, y: column.top + placed.y), column: index))
    }
    state.placedAhead.sort()
    state.figuresAtTop += figures.top.count
    state.figuresAtBottom += figures.bottom.count
  }

  private enum SegmentEnd: Equatable {
    case limit
    case full
    case explicitBreak
    case oversized(OversizedItem)
  }

  private struct Segment {
    var state: FillState
    var end: SegmentEnd
    var bottom: CGFloat
    var nextHeight: CGFloat?
  }

  private var laterRegion: [ColumnSpace] {
    following.columns.enumerated().map { i, column in
      space(column, of: following, top: 0, height: following.height, isLast: i == following.columns.count - 1)
    }
  }

  private func space(_ column: MarkdownRegion.Column, top: CGFloat, height: CGFloat, isLast: Bool) -> ColumnSpace {
    space(column, of: region, top: top, height: height, isLast: isLast)
  }

  private func space(
    _ column: MarkdownRegion.Column, of region: MarkdownRegion, top: CGFloat, height: CGFloat, isLast: Bool
  ) -> ColumnSpace {
    ColumnSpace(
      x: column.x, top: top, width: column.width, height: height, fullHeight: region.height, isLastInRegion: isLast,
      obstacles: region.exclusions.map { $0.offsetBy(dx: -column.x, dy: -top) }
        .filter { $0.maxY > 0 && $0.maxX > 0 && $0.minX < column.width })
  }

  private func fillColumns(from start: FillState, top: CGFloat, height: CGFloat, limit: Int) -> Segment {
    var out = Segment(state: start, end: .full, bottom: top)
    let spaces = region.columns.enumerated().map { i, column in
      space(column, top: top, height: height, isLast: i == region.columns.count - 1)
    }
    var bottomFigures: [(Figures, Int)] = []
    columns: for (i, whole) in spaces.enumerated() {
      let state = out.state
      let isTextDone = state.cursor.block >= limit
      let rule = isTextDone ? .none : flow.rules[state.cursor.block].breakBefore
      if rule == .region, state.cursor.isAtBlockStart, state.lastTextBlock != nil {
        out.end = .explicitBreak
        break
      }
      let later = Array(spaces[(i + 1)...]) + laterRegion
      let figures = self.figures(state, spanning: .column, column: whole, later: later, limit: limit)
      if let next = figures.nextHeight { out.nextHeight = min(out.nextHeight ?? .infinity, next) }
      take(figures, in: whole, index: i, into: &out.state)
      if let last = figures.top.last { out.bottom = max(out.bottom, top + last.end) }
      if !figures.bottom.isEmpty {
        out.bottom = max(out.bottom, top + figures.above + figures.below)
        bottomFigures.append((figures, i))
      }
      if isTextDone {
        out.end = .limit
        if hasPendingInColumns(out.state) { continue }
        break
      }
      let column = space(
        region.columns[i], top: top + figures.above,
        height: whole.lowestTop(height: figures.below) - figures.above, isLast: whole.isLastInRegion)
      let elsewhere = Set(out.state.pending + out.state.placedAhead)
      let work = ColumnWork(
        column: column, later: later, limit: limit, elsewhere: elsewhere,
        sides: out.state.pending.filter { isWrapped($0) && span(of: $0) == .column })
      let (result, nextHeight) = fillColumn(work, from: out.state.cursor)
      if let nextHeight {
        let needed = whole.heightNeeded(below: figures.above + nextHeight, forFoot: figures.below)
        out.nextHeight = min(out.nextHeight ?? .infinity, needed)
      }
      switch result {
      case .oversized(let item):
        out.end = .oversized(item)
        break columns
      case .leftTo(let index):
        out.end = .full
        if index >= spaces.count - i - 1 { break columns }
      case .filled(let filled):
        out.bottom = max(out.bottom, column.top + filled.height + figures.below)
        add(filled, at: CGPoint(x: column.x, y: column.top), width: column.width, column: i, to: &out.state)
        switch filled.end {
        case .limit:
          out.end = .limit
          if limit == flow.count, hasPendingInColumns(out.state) { continue }
          break columns
        case .explicitBreak(let kind):
          out.end = .explicitBreak
          if kind == .region || i == spaces.count - 1 { break columns }
        case nil:
          out.end = .full
        }
      }
    }
    if out.end == .full, out.state.cursor.block >= limit, limit < flow.count || !hasPendingInColumns(out.state) {
      out.end = .limit
    }
    let used = out.bottom - top
    for (figures, i) in bottomFigures {
      let y = footTop(
        of: figures, in: spaces[i], below: used - figures.below, isAtFoot: out.end == .full && height.isFinite)
      for placed in figures.bottom {
        out.state.stacks.append(
          stack(placed.figure, at: CGPoint(x: spaces[i].x, y: top + y + placed.y), column: i))
      }
      out.bottom = max(out.bottom, top + y + figures.below)
    }
    return out
  }

  private func footTop(of figures: Figures, in space: ColumnSpace, below top: CGFloat, isAtFoot: Bool) -> CGFloat {
    let lowest = space.lowestTop(height: figures.below)
    return isAtFoot ? lowest : min(lowest, space.clearTop(from: top, height: figures.below))
  }

  private func isWrapped(_ block: Int) -> Bool {
    if case .wrap = flow.placement(of: block) { true } else { false }
  }

  private func add(_ filled: FilledColumn, at origin: CGPoint, width: CGFloat, column: Int?, to state: inout FillState)
  {
    let start = state.cursor
    state.cursor = filled.cursor
    state.relaxed += filled.relaxed
    for row in filled.rows where row.isForced {
      state.addForced(OversizedItem(source: row.source, neededSize: row.neededSize))
    }
    for side in filled.sides {
      let place = CGPoint(x: origin.x + side.origin.x, y: origin.y + side.origin.y)
      state.stacks.append(stack(side.figure, at: place, column: column))
    }
    if !filled.rows.isEmpty {
      state.stacks.append(
        PlacedStack(
          origin: origin, width: width, column: column, rows: filled.rows, height: filled.height, isText: true))
    }
    if column ?? 0 == 0 { state.linesInFirstColumn += filled.rows.filter(\.countsAsBodyLine).count }
    let placed = Set(filled.rows.map(\.start.block) + filled.sides.map(\.block))
    state.pass(from: start, placed: placed) { flow.placement(of: $0) != .inline }
  }

  private func balanced(_ whole: Segment, from start: FillState, top: CGFloat, limit: Int) -> Segment {
    guard region.columns.count > 1 else { return whole }
    let rows = whole.state.stacks.dropFirst(start.stacks.count).flatMap(\.rows)
    let isEven = Set(region.columns.map(\.width)).count == 1 && region.exclusions.isEmpty
    let content = rows.reduce(0) { $0 + $1.facts.height }
    let first = isEven ? content / Double(region.columns.count) : 0
    let shorter = ColumnBalance.smallestHeight(from: first, below: Double(whole.bottom - top)) { height in
      let trial = fillColumns(from: start, top: top, height: CGFloat(height), limit: limit)
      let isComplete = trial.end == whole.end && trial.state.isLike(whole.state)
      return (isComplete ? trial : nil, trial.nextHeight.map { Double($0) })
    }
    return shorter ?? whole
  }

  func fill(from start: MarkdownPosition, minimumStartLines: Int) -> MarkdownFragment {
    var state = FillState(start)
    var used: CGFloat = 0
    var reason: EndReason?
    var wideFigures: Figures?
    var isJustBelowFigures = false
    var run = KeptRun()
    var beforeRun: (state: FillState, used: CGFloat) = (state, used)
    let page = space(region.fullWidthColumn, top: 0, height: region.height, isLast: true)
    let wide = { space(region.fullWidthColumn, top: used, height: region.height - used, isLast: true) }

    while reason == nil {
      let isAtHeading = isSpanningHeading(state.cursor)
      if wideFigures == nil, !isAtHeading {
        let column = wide()
        let figures = self.figures(state, spanning: .all, column: column, later: laterWide, limit: flow.count)
        take(figures, in: column, index: nil, into: &state)
        used += figures.above
        isJustBelowFigures = !figures.top.isEmpty
        wideFigures = figures
        continue
      }
      let isTextDone = state.cursor == textEnd
      if isTextDone, !hasPendingInColumns(state) { break }
      if !isTextDone, state.cursor.isAtBlockStart, flow.rules[state.cursor.block].breakBefore == .region,
        state.lastTextBlock != nil
      {
        reason = .explicitBreak
        break
      }
      let last = isJustBelowFigures || isTextDone ? nil : state.lastTextBlock
      let top = used + (last.map { flow.gap(after: $0, before: state.cursor.block) } ?? 0)
      let bottom = page.lowestTop(height: wideFigures?.below ?? 0)
      isJustBelowFigures = false
      if !isTextDone, isSpanning(state.cursor.block) {
        let before = (state, used)
        reason = addSpanning(to: &state, used: &used, top: top, bottom: bottom)
        let added = textStacks(state, addedTo: before.0)
        if reason == nil {
          let known = run.rowCount
          for row in added.flatMap(\.rows) { run.add(row.facts) }
          if let first = run.firstRow, first >= known { beforeRun = before }
        } else if run.linesNeeded > 0, isBroken(run, by: added, endingAt: state.cursor) {
          if beforeRun.state.lastTextRow != nil {
            (state, used) = beforeRun
            reason = .regionFull
          } else {
            state.giveUpRun(after: state.lastTextRow)
          }
        }
        continue
      }
      let limit = (state.cursor.block..<flow.count).first { isSpanning($0) } ?? flow.count
      let columns = { (limit: Int) -> Segment in
        let segment = fillColumns(from: state, top: top, height: bottom - top, limit: limit)
        return isBalanced(segment.end, isOver: limit == flow.count)
          ? balanced(segment, from: state, top: top, limit: limit) : segment
      }
      var segment = columns(limit)
      let added = textStacks(segment.state, addedTo: state)
      if segment.end == .limit {
        let known = run.rowCount
        let rows = added.flatMap(\.rows)
        for row in rows { run.add(row.facts) }
        if let first = run.firstRow, first >= known {
          let block = rows[first - known].start.block
          let above = block > state.cursor.block ? columns(block) : nil
          beforeRun = above.map { ($0.state, max(used, $0.bottom)) } ?? (state, used)
        }
      } else if run.linesNeeded > 0, isBroken(run, by: added, endingAt: segment.state.cursor) {
        if beforeRun.state.lastTextRow != nil {
          (state, used) = beforeRun
          reason = .regionFull
          break
        }
        segment.state.giveUpRun(after: added.first?.rows.last ?? state.lastTextRow)
      }
      if segment.state.stacks.count > state.stacks.count { used = max(used, segment.bottom) }
      state = segment.state
      switch segment.end {
      case .limit where limit == flow.count: reason = state.pending.isEmpty ? .finished : .regionFull
      case .limit: break
      case .full: reason = .regionFull
      case .explicitBreak: reason = .explicitBreak
      case .oversized(let item): reason = .oversized(item)
      }
    }

    let isEmpty = state.stacks.isEmpty && wideFigures?.bottom.isEmpty != false
    if case .oversized = reason, !isEmpty { reason = .regionFull }
    if let figures = wideFigures, !figures.bottom.isEmpty {
      let isAtFoot = reason == .regionFull && state.cursor != textEnd && region.height.isFinite
      let foot = footTop(of: figures, in: page, below: used, isAtFoot: isAtFoot)
      let x = region.fullWidthColumn.x
      for placed in figures.bottom {
        state.stacks.append(stack(placed.figure, at: CGPoint(x: x, y: foot + placed.y), column: nil))
      }
      used = foot + figures.below
    }
    return finished(state, from: start, used: used, reason: reason, minimumStartLines: minimumStartLines)
  }

  private func isBalanced(_ end: SegmentEnd, isOver: Bool) -> Bool {
    switch end {
    case .limit: !isOver || region.balance != .never
    case .explicitBreak: region.balance == .always
    case .full, .oversized: false
    }
  }

  private func hasPendingInColumns(_ state: FillState) -> Bool {
    state.pending.contains { span(of: $0) == .column }
  }

  private var laterWide: [ColumnSpace] {
    [
      space(following.fullWidthColumn, of: following, top: 0, height: following.height, isLast: true)
    ]
  }

  private func isSpanning(_ block: Int) -> Bool {
    guard span(of: block) == .all else { return false }
    return flow.placement(of: block) == .inline
  }

  private func isSpanningHeading(_ cursor: TextCursor) -> Bool {
    cursor.block < flow.count && isSpanning(cursor.block) && isHeading(cursor.block)
  }

  private func isHeading(_ block: Int) -> Bool {
    if case .heading = flow.document.blocks[block].kind { true } else { false }
  }

  private func textStacks(_ state: FillState, addedTo before: FillState) -> [PlacedStack] {
    state.stacks.dropFirst(before.stacks.count).filter(\.isText)
  }

  private func isBroken(_ run: KeptRun, at cursor: TextCursor) -> Bool {
    guard cursor.isAtBlockStart else { return run.isBroken(beforeHeading: false) }
    guard let next = (cursor.block..<flow.count).first(where: { flow.placement(of: $0) == .inline }),
      flow.rules[next].breakBefore == .none
    else { return false }
    return run.isBroken(beforeHeading: isHeading(next))
  }

  private func isBroken(_ run: KeptRun, by added: [PlacedStack], endingAt end: TextCursor) -> Bool {
    let isInFirstColumn = { (stack: PlacedStack) in stack.column == added.first?.column }
    var after = run
    for row in added.filter(isInFirstColumn).flatMap(\.rows) {
      after.add(row.facts)
      if after.firstRow != run.firstRow { return false }
    }
    return isBroken(after, at: added.first { !isInFirstColumn($0) }?.rows.first?.start ?? end)
  }

  private func addSpanning(
    to state: inout FillState, used: inout CGFloat, top: CGFloat, bottom: CGFloat
  ) -> EndReason? {
    let column = space(region.fullWidthColumn, top: top, height: bottom - top, isLast: true)
    let work = ColumnWork(
      column: column, later: laterWide, limit: state.cursor.block + 1,
      elsewhere: Set(state.pending + state.placedAhead), keepsBlocksWhole: true)
    switch fillColumn(work, from: state.cursor).result {
    case .oversized(let item): return .oversized(item)
    case .leftTo: return .regionFull
    case .filled(let filled):
      add(filled, at: CGPoint(x: column.x, y: top), width: column.width, column: nil, to: &state)
      used = top + filled.height
      if case .limit = filled.end { return nil }
      return .regionFull
    }
  }

  private func canEverFit(_ block: Int) -> Bool {
    let isWide = span(of: block) == .all
    let here = isWide ? [region.fullWidthColumn] : region.columns
    let columns = here.map { space($0, top: 0, height: region.height, isLast: true) }
    return (columns + (isWide ? laterWide : laterRegion)).contains { column in
      let figure = flow.figure(block, in: column.size)
      return figure.fit.rank < 2 && column.holds(height: figure.size.height)
    }
  }

  private func finished(
    _ state: FillState, from start: MarkdownPosition, used: CGFloat, reason: EndReason?, minimumStartLines: Int
  ) -> MarkdownFragment {
    let isOver = state.cursor == textEnd && state.pending.isEmpty
    if start == .start, !isOver, state.linesInFirstColumn < minimumStartLines {
      return MarkdownFragment(flow, region, from: start, FillState(start), usedHeight: 0, endReason: .tooFewStartLines)
    }
    let waiting = state.pending.filter { !canEverFit($0) }.map { block in
      OversizedItem(source: flow.document.blocks[block].range, neededSize: neededSize(block))
    }
    var endReason = reason ?? (isOver ? .finished : .regionFull)
    if state.stacks.isEmpty, state.cursor == textEnd, let first = waiting.first, waiting.count == state.pending.count {
      endReason = .oversized(first)
    }
    return MarkdownFragment(flow, region, from: start, state, usedHeight: used, endReason: endReason, waiting: waiting)
  }

  private func neededSize(_ block: Int) -> CGSize {
    let width = span(of: block) == .all ? region.fullWidthColumn.width : region.columns.map(\.width).max() ?? 0
    let figure = flow.figure(block, in: ColumnSize(width: width, height: region.height))
    return if case .tooLarge(let size) = figure.fit { size } else { figure.size }
  }
}
