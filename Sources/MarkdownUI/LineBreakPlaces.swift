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
  private let wordEnds: Set<Int>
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
    wordEnds = Self.wordEnds(in: text)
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

  var sections: [Section] {
    var out: [Section] = []
    var start = 0
    for (i, c) in text.characters.enumerated() where c.isNewline || i == text.characters.count - 1 {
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
    let afterLastTab = visible.last { text.characters[$0].isTab }.map { $0 + 1 } ?? visible.lowerBound
    return (afterLastTab..<visible.upperBound).dropLast().filter { text.hasGap(after: $0) }
  }

  func lines(in section: Section, firstLine: Int, width: @escaping (Int) -> CGFloat) -> [(end: Int, isHyphenated: Bool)]
  {
    let narrowest = min(width(firstLine), width(firstLine + 1))
    let places = places(in: section, narrowestLine: narrowest)
    let segments = segments(section, places)
    let lines = ParagraphLines(segments, goal: goal) { Double(width(firstLine + $0)) }.lines
    return lines.map { line in
      let place = places[line.segments.upperBound - 1]
      return (place.end, place.kind == .hyphen)
    }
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
      if endWidth(piece, kind: out[out.count - 1].kind) > narrowestLine {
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
      let last = max(piece.lowerBound, visibleEnd(piece) - 1)
      return LineSegment(
        width: Double(widths.beforeNext[piece].reduce(0, +)), widthAtLineEnd: Double(endWidth(piece, kind: place.kind)),
        gaps: gapsBefore[piece.upperBound] - gapsBefore[piece.lowerBound],
        gapsAtLineEnd: gapsBefore[last] - gapsBefore[piece.lowerBound], breakAfter: place.kind)
    }
  }

  private func endWidth(_ piece: Range<Int>, kind: LineSegment.Break) -> CGFloat {
    let visible = piece.lowerBound..<visibleEnd(piece)
    guard let last = visible.last else { return 0 }
    let hyphen = kind == .hyphen ? hyphenations[piece.upperBound] ?? 0 : 0
    return widths.beforeNext[visible.dropLast()].reduce(0, +) + widths.atLineEnd[last] + (text.cutsAfter[last] ?? 0)
      + hyphen
      - hang(ofLineEndingWith: visible)
  }
}

private struct CharacterWidths {
  private(set) var beforeNext: [CGFloat]
  private(set) var atLineEnd: [CGFloat]

  init(_ line: CTLine, _ text: SpacedText) {
    beforeNext = [CGFloat](repeating: 0, count: text.characters.count)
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
    for (i, character) in text.characters.enumerated() where character.isTab {
      let widestTab = Self.widthAtLineStart(character, in: text)
      beforeNext[i] = widestTab
      atLineEnd[i] = widestTab
    }
  }

  private static func widthAtLineStart(_ character: SpacedText.Character, in text: SpacedText) -> CGFloat {
    let line = CTLineCreateWithAttributedString(text.original.attributedSubstring(from: character.range))
    return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
  }
}
