import CoreGraphics
import CoreText
import Foundation
import TypesetCore

enum LineBreaks {
  case fitting
  case newlinesOnly
  case given([Int])
}

struct LineStart: Hashable, Sendable, Codable {
  var character = 0
  var previousLine: LineEnding?
}

struct SetLine {
  let painted: PaintedLine
  let range: NSRange
  let ending: LineEnding?
  let indent: CGFloat
  let width: CGFloat
  let hang: CGFloat
  let alignment: ParagraphStyle.Alignment
  var room: TextRoom?
}

struct LineSetter {
  let string: NSAttributedString
  let setting: LineSetting
  let fontSize: CGFloat
  let limit: CGFloat?
  let breaks: LineBreaks
  var start = LineStart()
  var strut = LineSize()
  var rooms: TextRooms?

  private var breaksAtSegments: Bool { setting.breaksAtSegments || rooms != nil }

  private func indent(ofLine line: Int) -> CGFloat {
    setting.indent(ofLine: start.character == 0 ? line : line + 1)
  }

  func lines() -> [SetLine] {
    if case .fitting = breaks, limit.map({ $0 > 1 }) ?? true, breaksAtSegments || setting.justifies {
      return spacedLines()
    }
    return naturalLines()
  }

  private func naturalLines() -> [SetLine] {
    let typesetter = CTTypesetterCreateWithAttributedString(string)
    let s = string.string as NSString
    var out: [SetLine] = []
    for range in naturalRanges(typesetter) {
      let line = CTTypesetterCreateLine(typesetter, CFRange(location: range.location, length: range.length))
      let isLast = NSMaxRange(range) == string.length || s.isNewline(at: NSMaxRange(range) - 1)
      out.append(
        SetLine(
          painted: PaintedLine(line), range: range, ending: nil, indent: indent(ofLine: out.count),
          width: Self.visibleWidth(line), hang: 0, alignment: setting.alignment(ofLastLine: isLast)))
    }
    return out
  }

  private func naturalRanges(_ typesetter: CTTypesetter) -> [NSRange] {
    let n = string.length
    let s = string.string as NSString
    func lengthToNewline(from start: Int) -> Int {
      let newline = s.rangeOfCharacter(from: .newlines, range: NSRange(location: start, length: n - start)).location
      return newline == NSNotFound ? n - start : newline - start + 1
    }
    func length(from start: Int, line: Int) -> Int {
      switch breaks {
      case .newlinesOnly: return lengthToNewline(from: start)
      case .given(let lengths): return line < lengths.count ? lengths[line] : n - start
      case .fitting:
        guard let limit else { return lengthToNewline(from: start) }
        return CTTypesetterSuggestLineBreak(typesetter, start, Double(limit - indent(ofLine: line)))
      }
    }
    func lengthKeepingWords(from start: Int, line: Int) -> Int {
      if case .newlinesOnly = breaks { return length(from: start, line: line) }
      guard let limit, limit <= 1 else { return length(from: start, line: line) }
      return max(length(from: start, line: line), Self.wordEnd(s, from: start, n) - start)
    }
    var out: [NSRange] = []
    var start = self.start.character
    while start < n {
      let range = NSRange(location: start, length: max(1, lengthKeepingWords(from: start, line: out.count)))
      out.append(range)
      start = NSMaxRange(range)
    }
    return out
  }

  private static func wordEnd(_ s: NSString, from start: Int, _ n: Int) -> Int {
    let t = CFStringTokenizerCreate(
      nil, s, CFRange(location: start, length: n - start), kCFStringTokenizerUnitLineBreak, nil)
    guard CFStringTokenizerAdvanceToNextToken(t) != [] else { return n }
    let r = CFStringTokenizerGetCurrentTokenRange(t)
    return r.location + r.length
  }

  private static func visibleWidth(_ line: CTLine) -> CGFloat {
    CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line))
  }

  private struct BrokenLine {
    let characters: Range<Int>
    let visible: Range<Int>
    let ending: LineEnding
    let isLast: Bool
    var isHyphenated: Bool { ending.isHyphenated }
  }

  private func spacedLines() -> [SetLine] {
    let text = SpacedText(string, tightensPunctuation: setting.tightensPunctuation)
    let places = LineBreakPlaces(text, setting: setting, fontSize: fontSize)
    let fullWidth = { (line: Int) in (limit ?? .infinity) - indent(ofLine: line) }
    let broken = breaksAtSegments ? segmentLines(places, fullWidth) : naturallyBrokenLines(text, places)
    let rooms = self.rooms.map { self.rooms(of: broken, $0, places) }
    let width = { (line: Int) in rooms.map { $0[line].width - indent(ofLine: line) } ?? fullWidth(line) }
    let hangs = broken.map { $0.isHyphenated ? 0 : places.hang(ofLineEndingWith: $0.visible) }
    let hyphens = broken.map { $0.isHyphenated ? Hyphenation.hyphen(after: $0.characters.upperBound, in: text) : nil }
    var spacing = broken.map {
      LineSpacing(lastVisible: $0.visible.last ?? $0.characters.upperBound - 1, gaps: places.gaps(in: $0.visible))
    }

    var lines = ctLines(text.spaced(spacing), broken, text)
    let slack = { (lines: [CTLine], i: Int) in
      width(i) - Self.visibleWidth(lines[i]) - (hyphens[i]?.width ?? 0) + hangs[i]
    }
    let canStretch = limit != nil && !places.isRightToLeft
    var alignments = broken.map { setting.alignment(ofLastLine: $0.isLast) }
    for i in broken.indices where alignments[i] == .justified {
      guard canStretch else {
        alignments[i] = .left
        continue
      }
      let isLoose = slack(lines, i) > setting.looseLineLimit * width(i)
      let overflows = slack(lines, i) < -Self.greatestShrink
      if spacing[i].gaps.isEmpty || isLoose || overflows { alignments[i] = .left }
    }
    let justified = broken.indices.filter { alignments[$0] == .justified }
    for _ in 0..<Self.justifyingPasses {
      let uneven = justified.filter { abs(slack(lines, $0)) > Self.flushTolerance }
      if uneven.isEmpty { break }
      for i in uneven { spacing[i].spacePerGap += slack(lines, i) / CGFloat(spacing[i].gaps.count) }
      lines = ctLines(text.spaced(spacing), broken, text)
    }

    return broken.indices.map { i in
      let characters = broken[i].characters
      let isRespaced =
        !places.isRightToLeft && (spacing[i].spacePerGap != 0 || characters.contains { text.cutsAfter[$0] != nil })
      let edges =
        isRespaced
        ? GlyphEdges(lines[i], characters: text.characters[characters], cutsBefore: text.cutsBefore) : nil
      var painted = PaintedLine(lines[i], edges: edges)
      var visibleWidth = Self.visibleWidth(lines[i])
      if let hyphen = hyphens[i] {
        painted = painted.appending(hyphen, at: visibleWidth)
        visibleWidth += hyphen.width
      }
      return SetLine(
        painted: painted, range: text.range(of: characters), ending: broken[i].ending, indent: indent(ofLine: i),
        width: visibleWidth - hangs[i], hang: hangs[i], alignment: alignments[i], room: rooms?[i])
    }
  }

  private static let justifyingPasses = 3
  private static let flushTolerance: CGFloat = 0.01
  private static let greatestShrink: CGFloat = 1

  private func ctLines(_ string: NSAttributedString, _ lines: [BrokenLine], _ text: SpacedText) -> [CTLine] {
    let typesetter = CTTypesetterCreateWithAttributedString(string)
    return lines.map {
      let range = text.range(of: $0.characters)
      return CTTypesetterCreateLine(typesetter, CFRange(location: range.location, length: range.length))
    }
  }

  private func rooms(of lines: [BrokenLine], _ rooms: TextRooms, _ places: LineBreakPlaces) -> [TextRoom] {
    var bottom: CGFloat = 0
    return lines.enumerated().map { i, line in
      let size = places.size(of: line.characters, strut: strut)
      let room = rooms.room(
        from: bottom, height: CGFloat(size.height), atLeast: CGFloat(size.narrowest) + indent(ofLine: i))
      bottom = room.top + CGFloat(size.height)
      return room
    }
  }

  private func height(of line: BrokenLine, _ places: LineBreakPlaces) -> CGFloat {
    CGFloat(places.size(of: line.characters, strut: strut).height)
  }

  private func lineRooms(_ rooms: TextRooms, firstLine: Int, top: CGFloat) -> LineRooms {
    LineRooms(clearBelow: Double(rooms.clearBelow - top)) { line, y, size in
      let indent = indent(ofLine: firstLine + line)
      let room = rooms.room(
        from: top + CGFloat(y), height: CGFloat(size.height), atLeast: CGFloat(size.narrowest) + indent)
      return LineRoom(top: Double(room.top - top), width: Double(room.width - indent))
    }
  }

  private func segmentLines(_ places: LineBreakPlaces, _ width: @escaping (Int) -> CGFloat) -> [BrokenLine] {
    var out: [BrokenLine] = []
    let first = places.text.character(at: start.character)
    let startsInsideSection = first > 0 && !places.text.characters[first - 1].isNewline
    for section in places.sections(from: first) {
      var start = section.characters.lowerBound
      let previous = out.isEmpty && startsInsideSection ? self.start.previousLine : nil
      let bottom = out.last.flatMap { last in
        rooms.map { rooms(of: out, $0, places)[out.count - 1].top + height(of: last, places) }
      }
      let lines =
        limit == nil
        ? [(section.characters.upperBound, LineEnding(fitness: .normal))]
        : places.lines(
          in: section, firstLine: out.count, after: previous, strut: strut,
          rooms: rooms.map { lineRooms($0, firstLine: out.count, top: bottom ?? 0) },
          narrowestRoom: rooms?.narrowestLine ?? .infinity, width: width)
      for (end, ending) in lines {
        let characters = start..<end
        out.append(
          BrokenLine(
            characters: characters, visible: start..<places.visibleEnd(characters), ending: ending,
            isLast: end == section.characters.upperBound))
        start = end
      }
    }
    return out
  }

  private func naturallyBrokenLines(_ text: SpacedText, _ places: LineBreakPlaces) -> [BrokenLine] {
    naturalRanges(CTTypesetterCreateWithAttributedString(string)).map { range in
      let characters = text.character(at: range.location)..<text.character(at: NSMaxRange(range))
      return BrokenLine(
        characters: characters, visible: characters.lowerBound..<places.visibleEnd(characters),
        ending: LineEnding(fitness: .normal),
        isLast: characters.upperBound == text.characters.count
          || text.characters[characters.upperBound - 1].isNewline)
    }
  }
}

extension NSString {
  fileprivate func isNewline(at index: Int) -> Bool {
    UnicodeScalar(character(at: index)).map(CharacterSet.newlines.contains) ?? false
  }
}
