import CoreGraphics

enum RowFit: Hashable {
  case natural
  case shrunk
  case tooLarge(CGSize)
}
