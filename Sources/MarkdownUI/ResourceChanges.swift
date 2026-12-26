import Foundation
import MarkdownCore

public enum MarkdownResourceChange: Sendable, Hashable {
  case image(String)
  case reference(label: String, target: String?)
  case diagram(String)
  case code(String)
  case mathEngine
  case diagramEngine
}

struct ResourceChanges {
  private var changed: Set<MarkdownResourceChange>

  init(_ changed: [MarkdownResourceChange], from old: MarkdownResources, to new: MarkdownResources) {
    self.changed = Set(changed)
    if EngineInputs(old.math) != EngineInputs(new.math) || old.mathPreamble != new.mathPreamble {
      self.changed.insert(.mathEngine)
    }
    if EngineInputs(old.diagrams) != EngineInputs(new.diagrams) { self.changed.insert(.diagramEngine) }
  }

  func affect(_ block: MDBlock, in document: MarkdownDocument) -> Bool {
    switch block.kind {
    case .paragraph, .heading: affect(block.inlines)
    case .quote(let children): children.contains { affect($0, in: document) }
    case .list(let list): list.items.contains { $0.children.contains { affect($0, in: document) } }
    case .code(_, let body): changed.contains(.code(code(of: block, body, in: document)))
    case .mermaid(let body):
      changed.contains(.diagramEngine) || changed.contains(.diagram(code(of: block, body, in: document)))
        || changed.contains(.code(code(of: block, body, in: document)))
    case .math: changed.contains(.mathEngine)
    case .table(let table):
      table.rows.contains { $0.contains { affect($0.inlines) } } || affect(table.caption?.inlines ?? [])
    case .rule, .html: false
    }
  }

  private func code(of block: MDBlock, _ body: Range<Int>, in document: MarkdownDocument) -> String {
    block.code?.string
      ?? (document.source as NSString).substring(with: NSRange(location: body.lowerBound, length: body.count))
  }

  private func affect(_ inlines: [MDInline]) -> Bool {
    inlines.contains { inline in
      if case .atom(let atom) = inline.kind, affect(atom) { return true }
      return affect(inline.children)
    }
  }

  private func affect(_ atom: MDAtom) -> Bool {
    switch atom {
    case .math: changed.contains(.mathEngine)
    case .image(let image): changed.contains(.image(image.src)) || affect(markdown: image.caption)
    case .ref(let label, let target): changed.contains(.reference(label: label, target: target))
    case .annotation(let text, _, _, _): affect(markdown: text)
    case .emoji, .html, .lineBreak: false
    }
  }

  private func affect(markdown: String) -> Bool {
    guard !markdown.isEmpty else { return false }
    let document = MarkdownDocument(markdown)
    return document.blocks.contains { affect($0, in: document) }
  }
}

struct EngineInputs: Hashable, Codable {
  var configuration: JSEngines.Configuration?

  init?(_ engine: Any?) {
    guard let engine else { return nil }
    configuration = (engine as? JSEngines)?.configuration
  }
}
