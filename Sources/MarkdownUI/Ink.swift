import CoreGraphics
import Foundation

/// What a laid out thing's colour is for. Layout records it, drawing looks it up in the palette
indirect enum InkRole: Hashable, Sendable {
  case ink, ink2, ink3, surface, fill, codeBlock, hair, accent, accentInk, warn, link
  /// a heading's own colour, or that of the text around it when the palette gives headings none
  case heading(InkRole)
  /// a code token's, nil for the rest of the code
  case code(MarkdownTokenKind?)
  case highlight
  /// by the names the Markdown and the host use
  case annotation(String)
  case seal(String)
  /// a colour the source itself writes
  case fixed(MDColor)
}

struct Ink: Hashable, Sendable {
  var role: InkRole
  var alpha: Double = 1
  init(_ role: InkRole, alpha: Double = 1) {
    self.role = role
    self.alpha = alpha
  }
  func alpha(_ k: Double) -> Ink { Ink(role, alpha: alpha * k) }
}

extension MarkdownPalette {
  func color(_ ink: Ink) -> MDColor { color(ink.role).alpha(ink.alpha) }

  func cg(_ ink: Ink) -> CGColor { color(ink).cg }

  private func color(_ role: InkRole) -> MDColor {
    switch role {
    case .ink: colors.ink
    case .ink2: colors.ink2
    case .ink3: colors.ink3
    case .surface: colors.surface
    case .fill: colors.fill
    case .codeBlock: colors.codeBlock
    case .hair: colors.hair
    case .accent: colors.accent
    case .accentInk: colors.accentInk
    case .warn: colors.warn
    case .link: colors.link
    case .heading(let around): colors.heading ?? color(around)
    case .code(let kind): kind.flatMap { code.kinds[$0] } ?? code.plain
    case .highlight: marks.highlight
    case .annotation(let name): marks.annotations[name] ?? colors.link
    case .seal(let name): marks.seals[name] ?? colors.accent
    case .fixed(let c): c
    }
  }
}
