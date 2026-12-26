import CoreText
import Foundation
import TypesetCore

struct LineBreakPlaces {
  private static var locale: CFLocale { Locale(identifier: "en_US") as CFLocale }
  private static let gapStretchEms: CGFloat = 1.0 / 6

  struct Section {
    var characters: Range<Int>
    var visible: Range<Int>
  }

  private struct Place {
    var end: Int
    var kind: LineSegment.Break
  }

  let text: SpacedText
  let setting: LineSetting
  let fontSize: CGFloat
  let isRightToLeft: Bool
  private let widths: CharacterWidths
  private let gapsBefore: [Int]
  private let tabs: [Int]
  private let wordEnds: Set<Int>
  private let atoms: [(character: Int, size: LineSize)]
  private let hyphenations: [Int: CGFloat]

  init(_ text: SpacedText, setting: LineSetting, fontSize: CGFloat) {
    self.text = text
    self.setting = setting
    self.fontSize = fontSize
    let line = CTLineCreateWithAttributedString(text.tightened)
    isRightToLeft = (CTLineGetGlyphRuns(line) as! [CTRun]).contains { CTRunGetStatus($0).contains(.rightToLeft) }
    widths = CharacterWidths(line, text)
    gapsBefore = text.characters.indices.reduce(into: [0]) {
      $0.append($0[$0.count - 1] + (text.hasGap(after: $1) ? 1 : 0))
    }
    tabs = text.characters.indices.filter { text.characters[$0].isTab }
    wordEnds = Self.wordEnds(in: text)
    atoms = text.characters.indices.compactMap { i in
      guard text.characters[i].isAtom, let atom = text.atom(at: i) else { return nil }
      return (i, LineSize(above: Double(atom.ascent), below: Double(atom.descent), narrowest: Double(atom.width)))
    }
    hyphenations = setting.hyphenates ? Hyphenation.places(in: text) : [:]
  }

  private static func wordEnds(in text: SpacedText) -> Set<Int> {
    let s = text.original.string as CFString
    let tokens = CFStringTokenizerCreate(
      nil, s, CFRange(location: 0, length: CFStringGetLength(s)), kCFStringTokenizerUnitLineBreak, locale)
    var ends: Set<Int> = []
    while CFStringTokenizerAdvanceToNextToken(tokens) != [] {
      let range = CFStringTokenizerGetCurrentTokenRange(tokens)
      let end = text.character(at: range.location + range.length)
      if end > 0, !text.touchesBoxPadding(end - 1) { ends.insert(end) }
    }
    return ends
  }

  func sections(from first: Int) -> [Section] {
    var out: [Section] = []
    var start = first
    for (i, c) in text.characters.enumerated().dropFirst(first) where c.isNewline || i == text.characters.count - 1 {
      out.append(Section(characters: start..<i + 1, visible: start..<visibleEnd(start..<i + 1)))
      start = i + 1
    }
    return out
  }

  func visibleEnd(_ r: Range<Int>) -> Int {
    var end = r.upperBound
    while end > r.lowerBound, text.characters[end - 1].isTrimmedAtLineEnd { end -= 1 }
    return end
  }

  func hang(ofLineEndingWith visible: Range<Int>) -> CGFloat {
    guard setting.hangsPunctuation, let last = visible.last, CJKPunctuation.hangs(text.characters[last].first)
    else { return 0 }
    return widths.atLineEnd[last] + (text.cutsAfter[last] ?? 0)
  }

  func gaps(in visible: Range<Int>) -> [Int] {
    (startAfterTabs(in: visible)..<visible.upperBound).dropLast().filter { text.hasGap(after: $0) }
  }

  private func startAfterTabs(in visible: Range<Int>) -> Int {
    tabs(in: visible).last.map { $0 + 1 } ?? visible.lowerBound
  }

  private func tabs(in r: Range<Int>) -> ArraySlice<Int> {
    tabs[tabs.partitioningIndex { $0 >= r.lowerBound }..<tabs.partitioningIndex { $0 >= r.upperBound }]
  }

  func size(of characters: Range<Int>, strut: LineSize) -> LineSize {
    let atoms = self.atoms[
      self.atoms.partitioningIndex {
        $0.character >= characters.lowerBound
      }..<self.atoms.partitioningIndex {
        $0.character >= characters.upperBound
      }]
    return atoms.reduce(strut) { $0.union($1.size) }
  }

  func lines(
    in section: Section, firstLine: Int, after previous: LineEnding?, strut: LineSize, rooms: LineRooms?,
    narrowestRoom: CGFloat = .infinity, width: @escaping (Int) -> CGFloat
  ) -> [(end: Int, ending: LineEnding)] {
    let narrowest = min(width(firstLine), width(firstLine + 1), narrowestRoom)
    let places = places(in: section, narrowestLine: narrowest)
    var segments = segments(section, places)
    let start = { (segment: Int) in segment == 0 ? section.characters.lowerBound : places[segment - 1].end }
    if rooms != nil {
      for i in segments.indices { segments[i].size = size(of: start(i)..<places[i].end, strut: strut) }
    }
    let measureLine = { (r: Range<Int>) -> LineMeasure in
      let last = places[r.upperBound - 1]
      return measure(start(r.lowerBound)..<last.end, kind: last.kind)
    }
    let lines = ParagraphLines(
      segments, goal: goal, after: previous, measuredBy: tabs(in: section.characters).isEmpty ? nil : measureLine,
      rooms: rooms
    ) { Double(width(firstLine + $0)) }.lines
    return lines.map { (places[$0.segments.upperBound - 1].end, $0.ending) }
  }

  private var goal: LineGoal {
    switch setting.lineBreaking {
    case .lineByLine: .fullLines
    case .balanced: .evenWidths
    case .optimal:
      .evenSpacing(
        gapStretch: Double(Self.gapStretchEms * fontSize), looseLineLimit: Double(setting.looseLineLimit),
        fillsLastLine: setting.lastLineAlignment == .justified)
    }
  }

  private func places(in section: Section, narrowestLine: CGFloat) -> [Place] {
    var out: [Place] = []
    var start = section.characters.lowerBound
    for i in section.characters {
      let end = i + 1
      if end == section.characters.upperBound || wordEnds.contains(end) {
        out.append(Place(end: end, kind: .betweenWords))
      } else if hyphenations[end] != nil {
        out.append(Place(end: end, kind: .hyphen))
      } else {
        continue
      }
      let piece = start..<end
      if measure(piece, kind: out[out.count - 1].kind).width > Double(narrowestLine) {
        let inside = (start..<visibleEnd(piece)).dropFirst()
          .filter { !text.touchesBoxPadding($0 - 1) }
        out.insert(contentsOf: inside.map { Place(end: $0, kind: .insideWord) }, at: out.count - 1)
      }
      start = end
    }
    return out
  }

  private func segments(_ section: Section, _ places: [Place]) -> [LineSegment] {
    var start = section.characters.lowerBound
    return places.map { place in
      let piece = start..<place.end
      start = place.end
      let atLineEnd = measure(piece, kind: place.kind)
      return LineSegment(
        width: Double(widths.beforeNext(in: piece)), widthAtLineEnd: atLineEnd.width,
        gaps: gapsBefore[piece.upperBound] - gapsBefore[piece.lowerBound], gapsAtLineEnd: atLineEnd.gaps,
        breakAfter: place.kind)
    }
  }

  private func measure(_ characters: Range<Int>, kind: LineSegment.Break) -> LineMeasure {
    let visible = characters.lowerBound..<visibleEnd(characters)
    guard let last = visible.last else { return LineMeasure(width: 0, gaps: 0) }
    var x: CGFloat = 0
    var start = visible.lowerBound
    for tab in tabs(in: visible) {
      x = TabStops.systemDefault.end(
        ofTabAt: x + widths.beforeNext(in: start..<tab), letterSpacing: text.letterSpacing(of: tab))
      start = tab + 1
    }
    let hyphen = kind == .hyphen ? hyphenations[characters.upperBound] ?? 0 : 0
    let width =
      x + widths.beforeNext(in: start..<last) + widths.atLineEnd[last] + (text.cutsAfter[last] ?? 0) + hyphen
      - hang(ofLineEndingWith: visible)
    return LineMeasure(width: Double(width), gaps: gapsBefore[last] - gapsBefore[start])
  }
}

private struct CharacterWidths {
  private var beforeNextUpTo: [CGFloat]
  private(set) var atLineEnd: [CGFloat]

  init(_ line: CTLine, _ text: SpacedText) {
    var beforeNext = [CGFloat](repeating: 0, count: text.characters.count)
    atLineEnd = beforeNext
    var glyphs: [(x: CGFloat, character: Int)] = []
    for run in CTLineGetGlyphRuns(line) as! [CTRun] {
      let n = CTRunGetGlyphCount(run)
      var positions = [CGPoint](repeating: .zero, count: n)
      var advances = [CGSize](repeating: .zero, count: n)
      var indices = [CFIndex](repeating: 0, count: n)
      CTRunGetPositions(run, CFRange(), &positions)
      CTRunGetAdvances(run, CFRange(), &advances)
      CTRunGetStringIndices(run, CFRange(), &indices)
      for i in 0..<n {
        let character = text.character(at: indices[i])
        atLineEnd[character] += advances[i].width
        glyphs.append((positions[i].x, character))
      }
    }
    glyphs.sort { $0.x < $1.x }
    let end = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    for (i, glyph) in glyphs.enumerated() {
      beforeNext[glyph.character] += (glyphs[safe: i + 1]?.x ?? end) - glyph.x
    }
    beforeNextUpTo = beforeNext.reduce(into: [0]) { $0.append($0[$0.count - 1] + $1) }
  }

  func beforeNext(in r: Range<Int>) -> CGFloat { beforeNextUpTo[r.upperBound] - beforeNextUpTo[r.lowerBound] }
}
