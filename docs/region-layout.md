# 区域排版设计

对应需求：[issue #6](https://github.com/yhnocoder/better-swift-markdown/issues/6)

## 要解决的问题

现在的排版只有一种形态：给定一个宽度，把整份 Markdown 从上到下排成一列。电子书和杂志需要的是另一种形态，内容要依次流过许多块有限高的区域，一块排满了就接着排下一块，栏和页都是这样的区域。

这两种形态看起来不同，其实单栏只是一个特例，也就是只有一块区域，而且高度不限。所以本设计不在现有排版旁边再加一个分页模块，而是把排版核心改成“往区域里排内容”，再让单栏、分栏、分页和编辑器都建立在它上面。否则以后每个排版功能都要在两套代码里各写一遍。

需求已经在 issue 中确认，和设计关系最大的几条是：

- 一篇文章对应一份 Markdown。页面属于调用方，一页可以放多篇文章。
- 排版结果不可变。调用方可以试排，不满意就丢掉，不影响之前的结果。
- 分页内容只读，支持选择、复制和点击定位。编辑仍然使用单栏编辑器。
- 切换深色模式时，分页不变。
- 断栏、分页、跨栏和绕排由调用方在代码里指定，不增加 Markdown 语法。
- 脚注、竖排，以及在分页内容里编辑，都不在范围内。

## 现状

排版的主体是 `LayoutBuilder`。它从上往下遍历每个块，一边解析行内样式、测量公式和图片，一边断行并算出绝对坐标，最后得到一组可以绘制的 `Item`。`BlockLayout` 在它外面按顶层块缓存结果，编辑时只重排改动的块，编辑器的光标和选区也从这里取位置。

这个结构对单栏很合适，但有三处假设到了多区域排版就不成立了：

1. **内容和位置是一起算出来的。** 换一个宽度，或者从段落中间接着排，都要从解析行内样式开始重做。
2. **一个块总能完整放下。** 代码块的背景、表格的边框和引用的竖线都按整块画一次，没有办法在中间断开。
3. **颜色在排版时就写进了文字。** `InlineBuilder.attributes` 把 `theme.colors` 的颜色放进 `CTLine`，所以换颜色就要重新排版。

下面的设计依次去掉这三处假设。

## 总体结构

```
MarkdownDocument ＋ 排版参数 ＋ MarkdownResources
        │
        ▼
   MarkdownFlow        一篇文章，内容已备好，不含位置
        │  fill(区域, 起始位置)
        ▼
  MarkdownFragment     一块区域的排版结果，不可变
        │
        ├── end        下一次从哪里接着排
        ├── 位置查询    选区、点击、链接、图片
        └── draw(配色)
```

`fill` 是唯一的排版操作，它不修改 `MarkdownFlow`，相同的参数总是得到相同的结果。试排因此不需要专门的机制，丢掉返回值就是放弃。

```swift
let flowA = MarkdownFlow(articleA, typography: typography, resources: resources)
let flowB = MarkdownFlow(articleB, typography: typography, resources: resources)

let a = flowA.fill(MarkdownRegion(width: 628, height: 800, columns: 2, gap: 30))
let rest = 800 - a.usedHeight - spacing
let b = flowB.fill(
  MarkdownRegion(width: 628, height: rest, columns: 2, gap: 30),
  minimumStartLines: 5)

if b.isEmpty {
  startNextPage()
}
```

结果使用区域自己的坐标，左上角是原点。区域放在页面的什么位置由调用方决定，绘制前平移 `CGContext` 即可，所以排版核心完全不知道页面的存在。

单栏排版就是一块高度不限、只有一栏的区域。它和分页的差别只在于怎样处理太宽的内容：编辑器里的长代码行和宽表格可以横向滚动，纸面上不能。这个差别由排版选项 `overflow` 表示，`.allow` 允许内容超出栏宽，`.fit` 要求折行、压缩或缩小到放得下。`BlockLayout` 使用 `.allow`，与现在的显示一致；`MarkdownFlow` 默认使用 `.fit`。

## 从块到行

### 为什么以行为单位

内容要能在任意位置断开，最直接的做法是让段落、列表、表格各自实现“排一部分，返回剩余”。但是孤行控制、标题与正文同页和栏高平衡都要跨块比较断开的位置，如果断开的逻辑分散在每种块里，这些规则就要在每种块里各写一次。

所以我们先把每个块变成一串“行”，再由同一段代码决定在哪一行之后断开。这里的行（`Row`）是不能再分的一条横带，它可以是一行文字、一行代码、表格的一行、一张图或一个公式：

```swift
struct Row {
  var above: CGFloat
  var height: CGFloat
  var below: CGFloat
  var content: [Content]
}
```

第三个 PR 填充区域时，行再加上断开代价和对应的原文范围。

嵌套结构也能这样表示。列表的缩进体现在行的横坐标里；编号、引用的竖线、代码块的背景和表格的边框则记为“覆盖第几行到第几行的装饰”，编号只随该项的第一行显示。排进区域之后，装饰按实际落在这里的行重新生成，所以一个代码块跨两栏时，每栏都有完整的背景，圆角只出现在真正的开头和结尾。

行里的空白分两种。嵌套在引用或列表里的块总是跟着外层一起移动，它们之间的距离，以及代码块的内边距，都记在行自己的上下空白里。顶层块之间的距离由相邻的两块共同决定，沿用现在 `gap(after:before:)` 的规则，在填入区域时才计算。只有顶层的插图可以浮动，图片移到别处之后，它前后两段的距离仍然正确。栏里的第一行不计与上一块的距离，和现在第一个块的做法一致。

### 内容准备和生成行

原来的 `LayoutBuilder` 分成两步，分界是结果是否依赖宽度：

| 内容 | 准备（与宽度无关） | 生成行（依赖宽度） |
|---|---|---|
| 文字 | 解析样式，得到带属性的文字 | 断行 |
| 行内图片 | 自然尺寸，或占栏宽的比例 | 实际尺寸，图注断行 |
| 行内公式、引用、标注 | 自然排版和尺寸 | 比一整行还宽时才缩小 |
| 块级公式，以及段落里的 `$$…$$` | 自然排版和尺寸 | 比栏宽时重新排成多行 |
| Mermaid 图 | 自然尺寸 | 比栏宽时用限宽方式重排 |
| 代码 | 着色，制表符展开 | 折行 |
| 表格 | 每列的自然宽度和最小宽度 | 列宽，单元格断行 |

Core Text 通过 `CTRunDelegate` 得到行内图片等元素的尺寸，而它写在带属性的文字里，所以尺寸随宽度变化的元素需要特别处理。准备好的文字只在这些位置留下说明，生成行时复制一份文字，填入按当前宽度新建的元素，再创建 `CTTypesetter`。已经建好的元素不会修改，因此多个线程同时按不同宽度排版也不会互相影响。没有这类元素的段落直接共用准备好的文字，不需要复制。

表格单元格里按百分比设宽的图片仍按栏宽计算比例，但最宽不超过单元格的净宽。分配列宽时，这类图片只计入一列的自然宽度，不计入最小宽度，所以不会把表格撑出栏外。

准备的结果按块缓存，行按“块、起始位置、宽度、栏高”缓存。栏高也在其中，是因为放不下的内容按它缩小或断开。同一栏宽下的试排和栏高平衡因此不需要重新断行。遇到需要避开的矩形时，行还取决于纵向位置，这部分不缓存。

准备内容是惰性的，排到哪个块才准备哪个块，打开长文档时不必等全文处理完。唯一依赖前文的是计数，即第几个表格、代码块和任务项，以及同一张图第几次出现。它们只取决于语法树，可以预先快速扫一遍得到。

除了文档和排版参数，准备和生成行还有三项输入，它们现在是 `LayoutBuilder` 的属性，拆分后作为参数传入：

- 光标位置 `head`。它决定哪些标记和公式源码要展开。
- `LayoutMemo`。公式或 Mermaid 源码写到一半时，用它显示上一次成功的结果。
- `MDLayoutInfo`，即用户调整过的列宽、行高和代码是否折行。

前两项只在编辑时存在，`MarkdownFlow` 总是传空值，所以不影响结果的确定性。`MDLayoutInfo` 是文档的一部分数据，`MarkdownFlow` 也可以接收；使用 `.fit` 时，其中的列宽作为压缩之前的初始宽度，代码则一律折行。

### 资源不变的约定

`MarkdownResources` 的回答可能随时间变化，例如图片刚刚加载完成，或者代码着色稍后才到。如果同一个 `MarkdownFlow` 前后得到不同的回答，排版结果就会取决于之前试排过什么，已经保存的续排位置也会对不上。

所以我们约定，在一个 `MarkdownFlow` 的生命周期内，资源的回答不变。资源变化时，调用方指出变化的是哪些图片、引用或代码，得到一个新的 `MarkdownFlow`：

```swift
let next = flow.updating(resources: newResources, changed: [.image("a.png")])
```

变化的资源可以是图片、引用、某张 Mermaid 图或某段代码的着色，也可以是整个公式引擎或图形引擎（`.mathEngine`、`.diagramEngine`）。引擎从有到无、从无到有、自带引擎的字体或脚本改变，以及公式宏定义改变，库自己能够发现；调用方自己实现的引擎内部有变化时，需要由调用方指出。

哪些块用到了变化的资源，直接在语法树上判断，包括图注和批注里的公式与引用。这样没有准备过的块也能判断，例如从保存的分页结果恢复之后。之后的处理和内容修改后的更新完全相同。

### 单栏和编辑器

`BlockLayout` 保留现有的公开接口，内部的每一块改为由行组成。单栏和区域用同一段代码生成行，也用同一段代码把行放到位置上：单栏把一个块的所有行依次放好，区域把一栏里的行依次放好，块在栏顶或栏底被切断时多一个标记。顶层块在单栏里互不影响位置，所以“编辑时只重排改动的块，再重新累加高度”的做法不变，性能也不应该变差。

代码块和表格的滚动位置、拖动时的位移，都不影响行的内容，继续留在 `BlockLayout`。会影响内容的光标位置，则作为上面所说的参数传入。

`CaretGeometry` 里关于文字行的计算（点击落在哪个字符、某个位置的横坐标、一段文字的矩形）与块无关，会移到行上，由 `BlockLayout` 和 `MarkdownFragment` 共用。这样以后要在分页内容里编辑，不需要再改排版核心。

## 往区域里填行

### 接口

```swift
public struct MarkdownRegion: Sendable, Hashable {
  public struct Column: Sendable, Hashable {
    public var x: CGFloat
    public var width: CGFloat
  }
  public var columns: [Column]
  public var height: CGFloat
  public var exclusions: [CGRect]
  public var balance: Balance

  public init(width: CGFloat, height: CGFloat, columns: Int = 1, gap: CGFloat = 0)
}

extension MarkdownFlow {
  public func fill(
    _ region: MarkdownRegion,
    from start: MarkdownPosition = .start,
    following: MarkdownRegion? = nil,
    minimumStartLines: Int = 0,
    floats: FloatPolicy = .place,
    oversized: OversizedPolicy = .stop
  ) -> MarkdownFragment
}

public final class MarkdownFragment: Sendable {
  public let usedHeight: CGFloat
  public let bodyLineCount: Int
  public let end: MarkdownPosition
  public let endReason: EndReason
  public let relaxed: [RelaxedRule]
  public let forced: [OversizedItem]
  public let waitingFloats: [OversizedItem]
  public var isEmpty: Bool { get }
  public var isFinished: Bool { get }
}

public enum EndReason: Sendable, Hashable {
  case finished
  case regionFull
  case explicitBreak
  case tooFewStartLines
  case oversized(OversizedItem)
}

public enum Balance: Sendable, Hashable {
  case never
  case atEnd
  case always
}

public enum FloatPolicy: Sendable, Hashable {
  case place
  case deferred
}

public enum OversizedPolicy: Sendable, Hashable {
  case stop
  case force
}

public struct RelaxedRule: Sendable, Hashable {
  public enum Rule: Sendable, Hashable {
    case keepTogether
    case headingWithBody
    case paragraphLines
  }
  public var rule: Rule
  public var source: Range<Int>
}
```

每栏各有自己的横坐标和宽度，所以等宽和不等宽分栏是同一种情况，便捷的初始化方法用来生成等宽的栏。如果需要按指定顺序流过一系列互不相干的矩形，调用方依次对每个矩形调用 `fill` 即可。

`following` 是调用方接下来打算使用的区域。排版时经常要判断“留在这里还是移到后面”，例如页尾只剩 100pt 时，一张图是缩小放在这里，还是到下一页按原来的大小排。只看当前区域回答不了这个问题。没有传入时，假定下一块区域和当前区域相同。判断那里能否放下时按空栏计算，不考虑会先排入的浮动图。

`exclusions` 里的矩形应当包含它自己需要的边距，文字会一直排到矩形的边缘，行尾悬挂的标点还会伸进去一点。

### 基本过程

填充时从起始位置开始，依次把行放进当前栏，放不下时选一个断开的位置，剩下的行进入下一栏。所有栏都满了，就把断开的位置作为 `end` 返回。

一项内容在当前位置放不下，会按下面的顺序处理：

1. 当前栏已经排了内容，就移到下一栏。
2. 在空栏里也放不下，但是 `following` 的栏能放下，就留给下一块区域。
3. 两处都放不下，能断开的就断开，能缩小的就缩小，缩小不超过允许的最小比例。
4. 仍然放不下，就在它前面停下，用 `EndReason.oversized` 指明是哪一项、至少需要多大的地方。这一块区域里已经排了别的内容时，先以 `regionFull` 结束，下一次调用再报告，因为它可能只是被前面的内容占了地方。

判断后面的栏能否放下时，会避开 `following` 里的 `exclusions`。

因此图片的大小只取决于栏的大小，不取决于它碰巧落在栏里的什么位置。第 4 条适用于任何不能断开的行，包括区域比一行文字还矮的情况，所以默认情况下结果不会超出区域。

```swift
public struct OversizedItem: Sendable, Hashable {
  public var source: Range<Int>
  public var neededSize: CGSize
}
```

调用方得到这个结果后，可以换一块更大的区域，从同一个 `end` 再试。没有更大的区域可换时，传入 `oversized: .force`，这时可以缩小的内容继续缩小到放得下，不能缩小的内容照常排入并允许超出区域，两种情况都记录在 `forced` 里。被 `exclusions` 挡住、在哪里都排不下的浮动图也一样，等正文排完后照常排入。

### 保证有进展

调用方通常会循环调用 `fill`，所以必须保证循环能够结束。只要实际使用的下一块区域就是传入的 `following`，每次调用要么排入新的内容，要么把内容留给一块确定能放下它的区域，要么以 `oversized` 明确停下。使用 `.force` 时不会停下。

因此空结果只有三种来源：内容留给了 `following`，这时 `endReason` 是 `regionFull`；第一项就放不下，这时是 `oversized`；起排的行数不足，这时是 `tooFewStartLines`，由调用方决定是否换区域。

有两处容易让位置停滞不前，需要单独规定：

- **显式断开**：起始位置正好在要求断开的块之前，说明已经断开过，不再重复断开。要求断到下一栏的块碰巧已经在栏首时也一样。
- **重复表头**：表头加上至少一行正文避开 `exclusions` 后能放进这一栏时才重复表头，否则这一栏只排正文。

### 在哪里断开

可以断开的位置不一定合适，例如会把标题单独留在栏尾。每个位置按违反了哪些规则分级，需求中确认的优先级从高到低是：

1. 显式断栏或分页，必须在这里断开。
2. 要求保持完整的内容块不能断开。
3. 标题后面至少跟 `linesAfterHeading` 行正文，标题自己的几行也不分开。行数跨块累计，标题和正文有的跨栏、有的不跨栏时也一样。紧跟着图片或 Mermaid 图时，和图在同一栏就算满足；分隔线不算正文，继续往后数。
4. 段落在断开处的前后至少保留若干行。

第 3、4 条的行数默认都是 2。

填满一栏时，先找放得下的位置里最靠后、又不违反任何规则的一个。如果退到栏首也找不到，而 `following` 的栏同样无法满足，说明规则无法同时满足，这时从第 4 条开始依次放弃，直到找到为止。

只在栏首放弃规则是有意的。只要前面已经排了内容，把这个块移到下一栏总是可行的，不需要牺牲规则。放弃的规则和位置记录在 `relaxed` 里，调用方如果知道别处放得下，可以改用试排。

段落跨到下一块区域时，后半段会有几行取决于那里的宽度，所以按 `following` 第一栏的宽度判断。如果调用方实际使用了别的宽度，第 4 条就不能保证。

### 栏高平衡

`balance` 默认只在文章结束时生效。这时要找一个最小的高度，使剩余内容刚好排进所有栏。各栏等宽且没有需要避开的矩形时，行已经生成好了，试一个高度只需要重新走一遍行高；其他情况要重新生成受影响的行，代价会高一些，但是过程相同。

试排的每个高度都和真正排版一样先遵守全部规则，所以平衡不会比不平衡多放弃规则。

这里不能直接用二分查找。受孤行和标题规则影响，高度增加之后，内容反而可能多占一点地方，所以“放得下”并不随高度单调变化。我们从平均高度开始，按行边界形成的候选高度逐个向上试，第一个放得下的就是结果。

### 起排的最少行数

`minimumStartLines` 只在文章开头生效，要求第一栏至少排入这么多行正文，文章已经全部排完时不受限制。正文行包括段落、列表、引用中的文字行，代码的一行、表格的一行和一个块级公式也各算一行，表格自己的表头也算。标题、插图、Mermaid 图、浮动的表格、图注、表格标题和重复的表头不算。`bodyLineCount` 使用同样的定义。

### 跨栏内容

跨栏的块把区域分成上下几段。上段的内容先在自己的各栏里平衡，跨栏块占据全宽，下段再从剩余高度重新分栏。跨栏块放不下时整体移到下一个区域。

留在原文位置时，它前面的正文到此为止，页尾可能因此留白。如果不希望留白，应当使用下面的浮动方式。

## 浮动的图片、表格和续排位置

### 浮动

插图和表格默认留在原文位置，调用方可以改为浮动，插图还可以绕排：

```swift
public enum Placement: Sendable, Hashable {
  case inline
  case top(maximumLead: Int)
  case bottom(maximumLead: Int)
  case wrap(side: Side, width: CGFloat, spacing: CGFloat)
}
```

能够浮动的是三种顶层块：只包含一张图片的段落、Mermaid 图和表格。绕排只用于前两种。其他内容设置了也按原文位置排。下文说的“图”，除非另外说明，也包括浮动的表格。

表格和图片有一点不同：它可以有很多行，比一整页还高，又不能像图片那样按高度缩小。所以表格只在能够整个放进当前区域或 `following` 时才浮动，否则留在原文位置，按行断开并重复表头，和没有设置浮动时完全一样。这样调用方可以写“所有表格都浮动”，不必先知道每个表格有多高。

这个判断取决于区域的大小，在填充每个区域时进行，只检查可能排进这个区域的表格。已经推迟的、提前排好的和已经从中间断开的表格不再重新判断，否则后面的区域大小不同时，同一个表格会排两次，或者前后两部分的宽度不同。推迟之后，实际的区域比 `following` 小，表格放不下时，和其他图一样等到正文排完再处理。

`maximumLead` 限制图最多比原文位置提前几块。块按正文计数，包含小标题和列表，也包含留在原文位置的长表格，不包含同样浮动到顶部或底部的图。填充一个区域前，先看已经推迟的图，再看起始位置之后 `maximumLead` 块以内的图，能放下就排入。放不下的图推迟到下一个区域，正文继续往下排。填充到一半才进入提前范围的图，也留给下一个区域，不会回头重排已经填好的栏。每个区域在顶部和底部各最多放几张图由排版选项决定，默认不限；样本的版面是每页顶部一张。

跨栏的图排在整个区域的顶部或底部。如果区域以跨栏标题开头，顶部的图排在标题下面；标题由调用方绘制时，区域本来就从标题下方开始，效果相同。不跨栏的图在开始填每一栏之前决定，排在这一栏的顶部或底部。底部的图放在最低的一处空位，区域底边被 `exclusions` 占用时放在它上方。栏高平衡、正文提前结束或区域无限高时，底部的图紧跟在各栏下方，而不是留在区域的最底端。

图在空区域和 `following` 里都放不下时，仍然不妨碍正文，它继续等待，同时列在 `waitingFloats` 里，让调用方可以提前知道。直到正文排完、只剩这样的图时，才以 `oversized` 停下。

显式分页不会强制先排完等待中的图，它们可以出现在分页之后。不希望这样的图应当留在原文位置。

有时带着图排不下几行正文，去掉图却可以。是否值得这样做由调用方判断，所以 `floats: .deferred` 让这次排版把图全部推迟，用试排比较两种结果即可。正文已经排完时它不起作用，否则循环调用不会结束。

### 绕排

`.wrap` 把插图放在栏的一侧，后面的文字排在它旁边。图的顶部和它之后第一行文字对齐，文字行变窄，直到图的底部。前一段先结束时，后面的段落、列表和标题接着绕排。引用、表格、代码块、块级公式、另一张图和跨栏内容不参与绕排，它们从图的底部以下开始。

剩余宽度不足以排文字时，绕排没有意义，图按原文位置单独占一行。界限由排版选项 `minimumWrapEms` 设置，以正文字号为单位，默认是 8。栏里剩余的高度放不下图时，图和浮动的图一样记入 `pending`，推迟到下一栏顶部，正文继续排。

需要让图落在两栏之间等更自由的位置时，由调用方自己绘制图片，并把它占用的矩形写进 `exclusions`。文字行遇到这些矩形时，使用这一行上最宽的一段空白，不在矩形两侧同时排字；不能变窄的内容则移到矩形以下。

### 续排位置里有什么

图可以推迟，也可以提前，所以仅仅记录“正文排到哪里”是不够的。例如图在段落 A 和 B 之间，这一页没有放下图，却已经排到了 B 的中间，如果只记正文位置，这张图就丢了。因此 `end` 包含三部分：

```swift
public struct MarkdownPosition: Sendable, Hashable, Codable {
  public static let start: MarkdownPosition
  var text: TextCursor
  var pending: [Int]
  var placedAhead: [Int]
}
```

`pending` 是正文已经越过、但还没有排入的图，后面的区域会先尝试排入它们。`placedAhead` 是已经提前排过的图，正文走到原位置时跳过，然后从列表里移除。图用它是第几个顶层块来标识。

`MarkdownPosition` 是值，试排只会产生新的值，所以不会消耗原来那个 `end` 里待排的图。只要 `pending` 不为空，即使正文已经排完，`isFinished` 仍然是 `false`。

正文的位置不记行号，而是记录第几个块、块里的第几段文字，以及显示出来的文字中的位置（按 UTF-16 计），因为下一个区域的宽度可能不同，行号没有意义。用显示的文字而不是源码，是因为断点可能落在没有对应源码的地方，例如展开后的引用。表格记录到第几行，被迫从行内断开时再记录每个单元格各自的位置。

## 段落

### 参数

段落的样式集中在一个类型里。`typography.paragraphs` 为正文、各级标题、列表和引用分别给出样式，调用方可以对单个块覆盖：

```swift
public struct ParagraphStyle: Sendable, Hashable {
  public var alignment: Alignment?
  public var lastLineAlignment: Alignment?
  public var firstLineIndentEms: Double
  public var hangingIndentEms: Double
  public var spaceBeforeEms: Double?
  public var spaceAfterEms: Double?
  public var lineHeight: Double?
  public var trackingEms: Double?
  public var lineBreaking: LineBreaking
  public var looseLineLimit: Double
  public var tightensPunctuation: Bool
  public var hangsPunctuation: Bool
  public var hyphenates: Bool
}
```

名字以 `Ems` 结尾的值以这段文字的字号为单位。可以为空的几项在 `Metrics` 里已经有对应的值或规则，为空时沿用它们，这样同一个数不必写在两处。`lastLineAlignment` 为空时，两端对齐的段落末行左对齐，其他段落和 `alignment` 相同。

给出 `spaceBeforeEms` 或 `spaceAfterEms` 之后，它代替这一段自己的边距，相邻两块之间取两侧较大的一个；两侧都没有给出时，使用现在的边距合并规则。列表项之间也是如此，普通项和任务项相接、或者两个列表相接时没有例外。

`lineBreaking` 有逐行（`lineByLine`）、整段优化（`optimal`）和均衡（`balanced`）三种，均衡用于标题。默认样式与现在的单栏显示完全一致，即左对齐、无缩进、逐行断行、不处理标点。另外提供一套适合出版物的预设 `ParagraphStyles.publication`，正文、列表和引用采用两端对齐、整段优化、收窄标点间距和悬挂，不断词；标题采用均衡换行。收窄标点间距和悬挂因此默认关闭：编辑器使用同一套默认样式，默认打开会改变现有文档的显示。

样式只作用于段落和标题。表格单元格、图注和代码不受影响，只包含一张图片的段落也不使用这些设置，它始终居中；在列表和引用里，则只有指定了宽度的图片才这样处理。

段落从中间断到下一栏时，断开处的那一行不是段落的末行，所以仍然两端对齐；续排的部分不再首行缩进。样本中以“·”开头的段落不缩进，由调用方按块覆盖。

断开时前后保留的行数属于整篇文章的规则，因此和标题的规则一起放在排版选项里，栏和区域可以分别设置：

```swift
public struct KeepRules: Sendable, Hashable {
  public var linesAtColumnTop: Int
  public var linesAtColumnBottom: Int
  public var linesAtRegionTop: Int
  public var linesAtRegionBottom: Int
  public var linesAfterHeading: Int
}
```

区域对应需求中的“页”。断开处既是栏尾又是区域末尾时，使用区域的值。

### 两种断行方式

现在用 `CTTypesetterSuggestLineBreak` 逐行断开，每行尽量放满。它对单栏左对齐足够好，但窄栏两端对齐时，前一行放得太满会让后一行太松，字距忽大忽小。因此增加一种按整段优化的方式：先列出所有可以断行的位置，再用动态规划找出整段松紧最均匀的断法，也就是 Knuth–Plass 算法。

每个断点的代价由这一行要拉开多少决定，相邻两行松紧相差太多、行尾是连字符、连续两行都以连字符结尾时再加上额外的代价。

逐行断开的方式仍然保留，单栏编辑器继续使用它。这不是为了兼容，而是编辑本身的需要：按整段优化时，在段尾输入一个字可能改变前面几行的断法，正在编辑的文字会跳动。两种方式只在选择断行位置时不同，之后生成行的代码是同一份。

段落被断到下一个区域时，剩余部分从断开处重新优化。如果栏宽相同，按整段优化得到的断行和原来一致，因为一条最优路径的后半段本身也是最优的。代价中有两项取决于前一行：相邻两行的松紧相差多少，以及是否连续以连字符结尾。所以续排位置还要带上前一行的松紧等级和它是否以连字符结尾，这个结论才成立。

图片绕排时每行的宽度取决于它的纵向位置，而行高又可能因为公式而不同。这时动态规划的状态增加当前高度。没有遇到需要避开的矩形时不增加，避免无谓的计算。

### 找不到合适的断法

栏很窄时，动态规划可能找不到松紧合适的断法，例如一行里只有一个很长的网址。这时允许超过松紧限度的行，这些行改为左对齐，它们的代价随空白的比例增加，所以宁可有几行稍松，也不会让一个短词单独占一行。只有一个词比整行还宽时，才在词的内部断开，这和现在的逐行断行一致。

行内的公式、引用和标注不能断开，如果一整行都放不下，就让它单独占一行并缩小到栏宽。缩小受最小比例限制，达到下限时按 `oversized` 处理。

### 两端对齐和标点

断行确定之后，用字距属性（`kCTKernAttributeName`）调整每行的宽度，再由 Core Text 生成 `CTLine`。间距只加在空格处，以及中文字符与相邻的字、公式或英文之间，不拉开英文单词内部的字母。弯引号、撇号和间隔号中英文共用，旁边有中文字符时才加。左括号之后、右括号和句读之前、破折号和省略号的中间也不加。

Core Text 不对公式这类占位元素使用字距，所以加在它们后面的间距算进占位的宽度，元素本身的位置和大小不变。含有从右向左文字的段落不拉开间距，按左对齐排。制表符的宽度取决于它在行里的位置，所以含有制表符的段落在断行时按候选行逐一计算宽度，间距也只加在一行最后一个制表符之后，这样制表位不会移动。

调整分两次进行，先处理标点，重新测量宽度，再分配剩余的间距。这是因为给一个字符设置字距后，字体自带的字偶间距不再对它生效。例如宋体的后引号紧跟前括号时，字体会把它们拉近一点，设置字距后这一点就没有了。如果按原来的宽度计算，行尾就对不齐。

没有使用 `CTLineCreateJustifiedLine`，因为它不能控制间距加在哪里，也不能和标点处理一起计算。也没有自己逐个绘制字形，因为用字距属性时，Core Text 仍然负责字形的选择和位置。

不过光标、选区和点击不能直接使用 `CTLineGetOffsetForStringIndex`。遇到字距时，它返回的是间隙中点，而不是字形的边界。拉开间距时这样正好，收窄标点时却会偏移，在宋体中甚至会出现后一个字符的位置比前一个更靠左。所以调整过间距的行记录每个字符的边界：根据字形位置计算，左侧收窄过的标点再加上收窄的量。没有调整过的行仍然使用 Core Text 的结果。

标点按以下方式处理：

- **避头尾**：行首不出现句号、逗号和右括号等，行尾不出现左括号和左引号等。可以断行的位置由 `CFStringTokenizer` 的断行模式给出，它已经遵守这些规则。区域设置要固定为英文，因为设置为中文时，它会把“世界”这样的词当作整体，可用的断点太少，不利于两端对齐。默认的逐行断行继续使用 `CTTypesetter`，它在宽度足够时同样遵守这些规则；需要处理标点或断词时，`CTTypesetter` 不知道行尾可以收窄或悬挂多少，所以逐行断行也从这些位置里选择。
- **连续标点的间距**：中文标点的字形通常只占全角宽度的一半，相邻时去掉多余的空白。句号和右括号等的空白在右侧，字距设在它自己身上；左括号等的空白在左侧，字距设在它前面的字符上。是否为全角、空白在哪一侧都根据字形的实际宽度和轮廓判断，因为同一个引号在中文字体和英文字体里宽度不同，繁体字体的句号和逗号则居中，不能收窄。
- **行尾标点悬挂**：行尾的逗号、顿号和句号伸出栏外，不计入行宽，中文和西文的都是如此，段落的末行也一样。没有宽度限制时不悬挂。伸出的部分算在绘制范围内，但不改变排版结果的宽度，调用方裁剪时要留出余量。
- **英文断词**：使用系统的断词接口，连字符单独绘制，不进入文字内容，因此不会被复制。网址、代码和含有数字或符号的词不断开，词两侧的括号、引号和句读不算在内。

后三项可以分别设置，避头尾始终生效。

一行需要拉开的空白超过行宽的一定比例时，不再两端对齐，改为左对齐。样本的 Web 实现使用 16%，这里用同样的默认值。

标题的均衡换行也使用动态规划，先使行数最少，再使各行宽度最接近。

## 各类内容怎样断开和缩小

| 内容 | 断开 | 放不下时 |
|---|---|---|
| 代码块 | 行与行之间 | 先折行 |
| 图片和图注 | 不断开 | 等比缩小图片，图注按新宽度重新断行 |
| Mermaid 图 | 不断开 | 先用现有的限宽方式重排，再等比缩小 |
| 行内公式、引用和标注 | 不断开 | 单独占一行，再等比缩小 |
| 块级公式，以及段落里的 `$$…$$` | 不断开 | 先换行，再等比缩小 |
| 表格 | 行与行之间，续排时重复表头 | 先压缩列宽，再整体缩小 |

这张表描述的是 `.fit`。使用 `.allow` 时，宽度超出不做处理，和现在的单栏显示一致。

每一类的最小缩放比例在排版选项里设置，也可以对单个块覆盖。默认图片为 0.25，Mermaid 图为 0.5，其余为 0.7。图片还可以设置最大宽高，它不受最小比例限制。图片先按最大宽高和栏宽缩小，和单栏显示相同，从这个大小算起，再为栏高缩小时才受最小比例限制。

列表、引用、代码块和表格被断开时，续排的部分保留同样的缩进、内边距和边框，断开处的边框画成直角。块与块之间的间距在栏首去掉，列表项和引用内部的间距也一样，所以各栏的第一行总是对齐的。

表格的一行比整栏还高时，允许从行内断开，各单元格分别在自己的文字行之间断开。表头重复显示的部分带有标记，复制时跳过，查询位置时可以区分。

现有的“`Table: …`”标题会和表格的最后几行保持在一起。补充样本里的表格标题写成“Table 1: …”，而且有的在表格前面，解析时只是普通段落，需要由调用方设置 `keepWithNext`。

### 公式换行

MathJax 从 3.2.2 升级到 4.1.3，因为 4 才支持自动换行。它和以前一样在 JavaScriptCore 中同步调用，不依赖浏览器：

- 给定宽度后，块级公式会在关系符和运算符处断开，仍然输出一张 SVG，`SVGImport` 和 `MathPicture` 不需要改变结构。
- 默认字体的一部分字形是异步加载的，`\mathbb`、`\mathfrak`、`\mathscr` 和 `\mathsf` 在同步环境里直接报错，所以改用 `@mathjax/mathjax-tex-font`，构建时不打包默认字体。
- 这套字体记录的括号尺寸是量出来的（1.198em），而 TeX 要求的是 1.2em，直接使用时 `\big(` 和行内的 `\binom` 会选到更大一号的括号。构建时改回了标准尺寸。
- `\text{…}` 中的中文仍然由系统字体测量，结果和以前相同。

`MathTypesetter.typeset` 增加宽度参数 `lineWidthEms`，缓存也按宽度区分。自然宽度放得下时不传宽度。换行和不换行各用一个 MathJax 文档，因为它的输出对象会保留上一次的容器宽度，共用时会影响后面不换行的公式。

有 `\tag` 时，公式在减去编号和 1em 间隔之后的宽度里换行，并与编号保持这个间隔。

升级后尺寸变化较明显的有：

| 公式 | 变化 |
|---|---|
| `array` | 两侧加上 LaTeX 的列间距，宽 1em，高 0.25em |
| `cases` | 宽 0.12em |
| 只有 `=` 或 `:=` 这类矮符号的公式 | 高度不再包含符号上下的空白，最多矮 0.43em |
| `\ce{…}` 中的箭头 | 窄约 1em |
| `\overrightarrow`、`\overbrace`、`\underbrace` | 矮 0.1–0.3em |
| `multline`、`flalign`、`xalignat` | 以前宽 5525em，现在是内容的宽度 |
| 块级公式里的 `\\` | 以前忽略，现在换行；行内公式仍然忽略 |

其余多数只有千分之几 em 的差别。`\scr`、`\bbFont`、`\divsymbol`、`\centercolon` 和不带参数的 `\frak` 在 MathJax 4 里不再是命令，会显示错误。

## 颜色

排版结果不再保存具体颜色，只记录用途，绘制时再查配色：

```swift
struct Ink: Hashable, Sendable {
  var role: InkRole
  var alpha: Double
}
```

用途包括正文、链接、标题、代码的各类词法单元、标注和引用标记等，也允许固定颜色，供 Mermaid 源码中直接写出的颜色使用。

公式和 Mermaid 图的路径现在已经按用途上色，但是公式的墨色仍然是排版时从文字属性里取出的具体颜色。除此之外，需要改为记录用途的还有：

- 文字的颜色和描边颜色。
- 下划线、删除线、高亮，以及行内代码和 `kbd` 的底色与边框。
- `RefBox`、`AnnotBox` 和 `FigureBox` 中保存的颜色。
- 列表符号、分隔线、引用竖线、代码块背景和表格边框等 `Item`。

文字使用 `kCTForegroundColorFromContextAttributeName`，颜色取自绘制环境。用途作为自定义属性写在文字里，Core Text 会在用途变化处自动分开 run。

每次绘制都从文字属性里读取用途、字体和描边，并为每个 run 创建颜色对象，会使编辑器的绘制时间增加 10%–20%。这些信息在排版时已经确定，所以每一行断好之后就整理成 `PaintedLine`，绘制时直接使用：

- 整行只有一种用途，并且没有描边和合成斜体时，设置一次颜色，再用 `CTLineDraw` 绘制整行。多数正文属于这种情况。
- 其他的行保存每个 run 的用途、描边宽度和倾斜程度，逐个 run 绘制。
- 高亮、下划线、删除线和行内代码底色的位置，以及行内公式和引用的位置，也保存在 `PaintedLine` 里。

`PaintedLine` 不包含具体颜色，切换配色时不需要重新生成。具体颜色由 `InkColors` 提供，它在每次绘制开始时创建，同一种用途只创建一次颜色对象，不在线程之间共享。

描边文字（`strongStroke`）需要单独处理，因为 `kCTStrokeWidthAttributeName` 的描边颜色不取自绘制环境，没有指定时总是黑色。所以描边宽度也改为自定义属性，绘制时把 `CGContext` 设为 `.fillStroke` 模式，再设置线宽和描边颜色。实测结果和现在的画法逐像素相同。

`MarkdownTheme` 相应分成两部分：`typography` 包含字体、尺寸和间距，参与排版；`palette` 只包含颜色，参与绘制。

这里有一处不兼容的改动。`CodeColors.keywordWeight` 和 `italicComments` 名义上属于颜色，实际会改变文字宽度，所以要移到 `typography`。如果保留在配色里，两套配色的取值不同，就会得到不同的分页。移动之后，关键字的粗细和注释的斜体只由 `typography` 决定。以前，配色里没有给某类词法单元指定颜色时，它的粗细和斜体也不生效，现在仍然生效，颜色则使用代码的普通颜色。

编辑器也会因此受益，切换深色模式时只需要重绘，不再重新排版。

## 由调用方指定的规则

不增加 Markdown 语法，所以断栏、跨栏和浮动等要求都通过一个函数给出。它接收顶层块，返回这个块的规则：

```swift
public struct BlockRule: Sendable, Hashable {
  public var breakBefore: Break
  public var keepTogether: Bool
  public var keepWithNext: Bool
  public var span: Span
  public var placement: Placement
  public var paragraph: ParagraphStyle?
  public var maximumSize: CGSize?
  public var minimumScale: CGFloat?
  public var captionPrefix: CaptionPrefix?
}

public struct FlowOptions: Sendable, Hashable {
  public var overflow: Overflow
  public var keep: KeepRules
  public var minimumScales: MinimumScales
  public var floatsPerRegion: Int?
  public var minimumWrapEms: CGFloat
}

public enum Break: Sendable, Hashable {
  case none
  case column
  case region
}

public enum Span: Sendable, Hashable {
  case column
  case all
}

public enum Overflow: Sendable, Hashable {
  case fit
  case allow
}

public struct MinimumScales: Sendable, Hashable {
  public var image: CGFloat
  public var diagram: CGFloat
  public var math: CGFloat
  public var table: CGFloat
  public var inline: CGFloat
}

extension MarkdownFlow {
  public init(
    _ document: MarkdownDocument, typography: MarkdownTypography, resources: MarkdownResources,
    info: MDLayoutInfo? = nil, options: FlowOptions = .init(),
    rule: @Sendable (MDBlock) -> BlockRule = { _ in BlockRule() })
}
```

例如让所有一级标题跨栏：

```swift
let flow = MarkdownFlow(article, typography: typography, resources: resources) { block in
  var rule = BlockRule()
  if case .heading(level: 1) = block.kind { rule.span = .all }
  return rule
}
```

用函数而不是字典，是因为调用方既可能按类型指定（所有一级标题跨栏），也可能按位置指定（这一张图浮动），函数可以同时满足两者。它在创建 `MarkdownFlow` 时对每个顶层块调用一次，此后不再调用。函数只看语法树，开销很小，而查找可以提前的图时，需要在准备内容之前就知道规则。

只包含一张图片的顶层段落视为插图，可以跨栏、浮动和绕排；表格可以跨栏和浮动。夹在文字中间的图片仍然是行内内容，不适用这些规则。

`captionPrefix` 用于“图 1”这样的编号，可以单独设置粗细、斜体和颜色。颜色从配色里的几种用途中选择，不写具体的颜色值，这样切换深色模式时会一起变化。它用于图片和带标题的表格；图片没有图注时单独显示前缀。它参与图注的测量和断行，但没有对应的源码，所以不会被复制。编号跟着图走，图被提前或推迟都不受影响。

`breakBefore` 可以要求断到下一栏或下一个区域。显式分页在这一层的含义就是断到下一个区域，`endReason` 会注明。一页有多篇文章时，是否真的翻页由调用方决定。

断开发生在这个块在正文里的位置，与图最后放在哪里无关。图浮动到区域顶部时，它原位置之后的正文仍从下一栏或下一个区域开始。跨栏内容留在原文位置时，已经结束了上面所有的栏，所以断到下一栏没有额外效果。

## 位置查询和选择

`MarkdownFragment` 提供以下查询，坐标都相对于区域的左上角：

- 某个点对应的源码位置，以及点到的链接、引用、图片或任务框。点到的公式由 `formula(at:)` 单独查询，因为点在公式上时，编辑器仍然需要得到源码位置。
- 全部图片、链接和引用、公式的位置，分别由 `images`、`links` 和 `formulas` 给出，重复的表头里的公式带有标记。
- 某个源码位置是否显示在这个区域里（`shows`），以及从这里开始的标题（`headings`）。图浮动到别处时，按它实际所在的区域回答。
- 一段源码在这个区域里的所有矩形，并标明是否为重复的表头。
- 每个块、每行和每栏的范围，每行的基线，以及不违反规则、可以断开的位置。行的范围是实际画出内容的宽度，块和栏的范围则是整栏宽。
- 实际用掉的高度、排入的正文行数和源码范围。

正文行数的定义见“起排的最少行数”。

可以断开的位置只包括栏和区域能够结束的地方，不包括段落里每一处可以换行的字符。换行由段落样式决定，整段优化时，单独一处能否换行不能说明结果，调用方也没有办法使用它；实际的换行位置由每行的源码范围给出。

选区始终是一段源码范围，而不是一组矩形。拖动时，每个区域把点换算成源码位置，再由各区域分别画出自己的部分，所以跨栏和跨页的选择不需要特别处理。复制时直接使用源码范围，内容自然符合原文顺序，也不会包含重复的表头。

点落在两栏之间或栏的空白处时，取最近的一栏，再取这一栏里最近的行。落在某栏最后一行下方时，取该栏末尾，这样向下拖动不会突然跳到另一栏。

跨文章的选择由调用方把每篇的范围接起来。

## 分页工具

整本书只有一份 Markdown 时，调用方不必自己管理区域，可以使用 `MarkdownPaginator`：

```swift
let book = MarkdownPaginator(flow, page: pageSize, margins: .facing(top: 30, bottom: 26, inside: 64, outside: 36), columns: 2, gap: 30)

let page = try await book.page(at: 3)
let place = try await book.page(containing: offset)
let count = book.pageCount
try await book.layoutAll()
```

它只负责按页面生成区域并调用 `fill`，没有自己的排版规则。上面是每页版面相同时的写法。不同页面需要不同的版面时，传入一个由页码得到版面的函数，每页可以有多块区域，内容按顺序流过它们：

```swift
public struct PageTemplate: Sendable, Hashable, Codable {
  public var size: CGSize
  public var regions: [PlacedRegion]
}

public struct PlacedRegion: Sendable, Hashable, Codable {
  public var origin: CGPoint
  public var region: MarkdownRegion
}

let book = MarkdownPaginator(flow) { pageIndex in
  pageIndex == 0 ? opening : body
}
```

因为知道所有页面的版面，它总是传入准确的 `following`，也就是后面第一块存在的区域，中间可以隔着没有区域的页。最多向后找 100 页，找不到时使用当前区域。

要求断到下一个区域的块，在这里表示翻页，本页剩余的区域会跳过；断到下一栏的块，如果已经在最后一栏，就进入下一块区域。

内容没有排完，而连续 100 页都没有任何进展时，抛出 `noProgress`。正文已经排完、但还有图等待排入时，也算没有排完，所以图不会悄悄丢失。取消时抛出 `CancellationError`；`page(at:)` 返回 `nil` 只表示没有这一页。

每一页都从上一页的 `end` 开始，所以第一次打开时，跳到第 100 页必须先排完前 99 页。为此 `pageCount` 在全文排完之前返回 `nil`，不给估算值，需要准确页数的调用方可以等待 `layoutAll()`。

`page(containing:)` 返回显示这个源码位置的那一页。浮动图按它实际所在的页计算；表格的一行跨页时，按目标单元格自己的进度判断，因为各格的进度不同。重复的表头算原来的那一行，隐藏的标记算它后面第一个显示出来的字符，块之间的空白算下一个块，文末算最后一块。

各页的起始位置可以保存下来，下次打开时直接从任意一页开始排，还没有排完也可以保存：

```swift
let saved = try await book.saved(resourcesVersion: version)
let isUsed = try await reopened.restore(saved, resourcesVersion: version)
```

保存的内容带有一份摘要，任何一项变化都会使它作废。摘要包括源码、排版参数和选项、所有块的规则、`MDLayoutInfo`、页面版面、公式宏定义和引擎、排版代码的版本、系统版本、处理器架构和首选语言。页面版面包括查找 `following` 时看过的页，即使那里没有区域。图片尺寸、引用和字体文件由调用方管理，库不会为了计算摘要而把它们全部读一遍，所以由调用方提供一个版本标识，一并计入。阅读进度和书签仍应保存源码位置，因为它在重新分页后依然有效。

排版代码的版本是一个常量，测试记录了一份固定内容的分页结果，结果变了而版本没有变时，测试会失败。

已经排好的页面结果可以在内存紧张时释放，只要起始位置还在，就能单独重排那一页。前面关于资源不变的约定保证重排的结果和原来相同。

分页工具没有更大的区域可以换，所以使用 `oversized: .force`，并汇总各页的 `forced`，供调用方检查。

## 内容修改后的更新

`MarkdownFlow` 不可变，修改后得到新的 `MarkdownFlow`，再由它得到新的分页结果：

```swift
let next = flow.updating(to: newDocument, info: info, rule: rule)
let updated = book.updating(to: next)
```

`rule` 每次都要传入，因为规则可以按位置来写，旧的规则对新的文档不一定正确。

每个块有一个身份。它的语法树、源码文字、规则、手动设置的尺寸和用到的资源都没有变时，身份不变。身份不变的块沿用已经准备好的内容，源码位置在第一次用到时才平移。图片和任务的序号会影响内容，但不影响排版，所以序号变化时只重新准备，身份不变。

断好的行不沿用。局部修改时，重排的只有几页，没有多少可省；后面的内容全部移位时，断行缓存只保留最近的几千行，对长文帮助有限。

分页结果的更新要多考虑一步。改动不仅影响它所在的页，还可能影响前一页，因为排前一页时可能已经看过后面的内容，例如检查孤行、寻找可以提前的图。所以每一页都记录自己最远看到了哪个块。填充区域的代码只能通过 `FlowReader` 读取块，由它统一记录，不会遗漏。向后寻找下一个跨栏块是唯一的例外，因为只有正文排到那里时，它才影响结果，那时已经记录过了。

一页同时满足以下三个条件时可以沿用，改动之前和之后的页都用同一条规则：

1. **起始位置相同**，包括等待中和已经提前排过的图，都按块的身份对应。
2. **看过的内容相同**。从起始的块开始，到最远看到的块为止，再加上从那里可以提前到的最远一张图，新旧文档中的块依次相同。后一段是必要的，因为新插入的图可能提前到这一页，而排旧的一页时它还不存在。
3. **区域相同**，一直比较到查找 `following` 时看过的最后一页。页码改变但区域相同时仍然可以沿用，例如左右页边距对调、栏宽不变时。

全文还没有排完就再次修改时，上一次还没有用到的旧页会继续保留，所以连续输入不会让后面的结果全部作废。

在一份 66 万字符、415 页的文档上，从头排完需要约 2.7 秒。改几个字时，对应新旧的块约 26 毫秒，重排约 5 毫秒。文首增加几行、后面全部移位时，重排约 0.86 秒。

## 线程

`MarkdownFlow` 和 `MarkdownFragment` 都不可变，可以在任何线程使用，内部缓存用锁保护，而且只影响速度，不影响结果。`fill` 是同步函数，由调用方决定在哪里执行。`MarkdownPaginator` 在后台按页排版，每页之间检查是否已取消。

每个分页工具使用一个专用的串行队列，不占用 Swift 并发的线程池。排版时可能要同步等待系统的字体服务，线程池的线程全部这样等待时，整个进程会停住。队列里一个任务只排一页，所以排全文期间，显示某一页的请求可以插入进来。

## PDF

`draw(in:)` 可以直接绘制到 PDF 的 `CGContext`，文字、公式和图形都是矢量。

使用 `MarkdownPaginator` 时，一次调用就能导出整本书：

```swift
try await book.writePDF(to: url, info: PDFInfo(title: "书名"), palette: palette, image: picture) { link in
  switch link.target {
  case .reference(let label, _): offsets[label].map { .source($0) }
  case .url: LinkDestination.web(link)
  }
}
```

闭包决定每个链接的目标：网址、本文的源码位置，或者返回 `nil` 表示不写。不提供闭包时使用 `LinkDestination.web`，它只接受 http、https 和 mailto。自己的闭包完全取代它，需要默认规则时可以在闭包里调用它。跨页的链接在每一页各算一个。

链接的位置本来就能查询，导出时把每个矩形写成 PDF 的链接区域，跨行的链接自然分成多个。`setURL` 不受当前变换矩阵影响，所以要先用 `ctx.ctm` 把矩形换算成页面坐标，内部跳转的位置也是如此。

跳转的位置只能在绘制它所在的那一页时登记，没有登记的链接会失效，而且不报错。第 100 页的链接指向第 3 页时，第 3 页早已写完。所以导出分两遍：先排完全文，收集所有链接和跳转的位置，再逐页绘制。

书签由标题生成，标题跳级时挂到最近的上级。书签的目标只写页码，因为带位置的目标会让阅读器放大到那一小块。

新文件先写到临时位置，全部成功后才替换原来的文件，所以取消或出错时原文件不变。

把多篇文章合成一个 PDF 时，只有调用方知道完整的页序，所以上面每一步都可以单独使用。自己用 `fill` 拼页的调用方，把一篇文章在每一页上的部分组成 `MarkdownPage`，再一次取得这篇文章的链接、跳转位置和标题：

```swift
let pages = pieces.map { MarkdownPage(index: $0.page, size: pageSize, parts: [.init(origin: $0.origin, fragment: $0.fragment)]) }
let marks = PDFPageMarks.marks(on: pages, placePrefix: "article-3/")
let bookmarks = PDFBookmark.tree(of: pages.flatMap(\.headings))
```

`marks` 和 `pages` 一一对应，绘制某一页时，依次对这一页上的每篇文章调用 `CGContext` 的 `addPDFMarks`，最后调用一次 `setPDFBookmarks`。前缀避免不同文章的位置重名。目标不在给出的页面里时，不写这个链接，因为 PDF 中没有登记的跳转会失效而不报错。使用分页工具时，对应的是 `pdfMarks(placePrefix:link:)` 和 `headings()`，内部是同一段代码。

## 代码组织

断行的动态规划和往栏里填行，都只处理数字：前者的输入是一串宽度，后者的输入是一串行高和断开代价。我们把它们放进新的内部目标 `TypesetCore`，只依赖 Foundation。这样可以用构造的数据直接测试边界情况，不需要字体，也不受系统版本影响，在 Linux 上也能运行。

`MarkdownFlow`、`MarkdownFragment` 和 `MarkdownPaginator` 放在 `MarkdownUI`，因为它们依赖 Core Text。

## 怎样确认正确

重构核心最大的风险是单栏显示悄悄改变。现有的 `BlockLayoutTests` 比较的是增量排版和重新排版的结果，如果两者同时改变，它发现不了。所以动手之前先用现在的代码生成一份基准，记录各类内容每一行的文字、位置和高度，再加上像素对比，重构后逐项比较。基准使用测试自带的字体，避免结果随系统字体变化。

区域排版用以下性质来测试，区域尺寸随机生成：

- 依次排完所有区域后，除去重复的表头，每个显示出来的字符恰好出现一次，每张图恰好出现一次。
- 除去记录在 `forced` 里的内容，没有内容超出区域；行尾悬挂的标点只允许超出栏宽规定的量。
- 循环调用总能结束。区域尺寸包括比一行文字还矮、比一个词还窄的情况。
- 没有记录在 `relaxed` 里的规则都得到满足；`oversized` 给出的大小确实放得下那一项。
- 相同输入重复调用，结果相同；中间插入任意次试排，结果也相同。
- 使用相同的排版参数和 `.allow` 时，一块高度不限的单栏区域的结果和 `BlockLayout` 相同。
- 切换配色后，所有位置不变。

版面效果用 issue 中的样本检查。样本是 34 页的一期杂志，重点看第 3–4 页的通栏插图和双栏正文，以及第 20、22 页的接排。它没有表格、代码块、块级公式和 Mermaid 图，表格和公式用补充的两篇论文检查，代码块和 Mermaid 图由我们准备。

## 实现顺序

工作分成四个 PR，按依赖关系排列，每个 PR 都不合入临时做法：

1. **重构排版核心，显示不变。** 先生成单栏排版的基准，再把颜色从排版结果中分离出来，然后把 `LayoutBuilder` 拆成内容准备和生成行。`BlockLayout` 的每一块仍然保存由行放置后得到的绘制元素。
2. **段落和公式。** 包括按整段断行、两端对齐、标点处理、断词、缩进和标题均衡换行，以及 MathJax 升级。另外单独提交一处修复：不限宽排版（`make(width: nil)` 和 `widestLine(at: nil)`）目前按 100000 点宽计算图片的百分比宽度，结果会达到几万点；修复后，按百分比设宽的图片不参与最大宽度的计算，并同时更新基准。
3. **区域填充。** 包括分栏、断开规则、续排位置、各类内容的断开和缩小、栏高平衡、跨栏、浮动和绕排，以及位置查询、选择和复制。从段落中间续排和图片绕排会改变行的结构，所以 `BlockLayout` 改为由行组成，以及把 `CaretGeometry` 中关于文字行的计算移到行上，也放在这个 PR 里。
4. **分页工具和 PDF。** 包括后台排版、保存分页结果、修改后的更新，以及 PDF 的链接和书签。

第一个 PR 不包含任何会改变显示的内容，这样基准一旦出现差异，就一定是重构造成的。MathJax 升级会改变公式高度，所以放在第二个 PR，并且单独提交，同时更新基准。

## 已经确认的取舍

1. **`MarkdownTheme` 有不兼容的改动。** `keywordWeight` 和 `italicComments` 直接移到 `typography`，不保留旧的写法，因为保留就意味着配色仍然可能影响排版。现有的调用方需要相应修改。
2. **MathJax 升级后，一部分公式的尺寸有变化。** 多数只有细微差别，变化较明显的列在“公式换行”一节。如果要求和现在完全一致，就只能留在 MathJax 3，自己实现公式换行。
3. **`MathTypesetter` 协议有不兼容的改动。** `typeset` 增加了宽度参数 `lineWidthEms`，因为公式换行必须知道行宽。自己实现这个协议的调用方需要相应修改，调用时仍然可以省略这个参数。
4. **行尾悬挂不区分中文和西文。** 开启 `hangsPunctuation` 后，西文的逗号和句号也伸出栏外。

## 已经验证的系统行为

设计依赖的几处系统行为，已经在 macOS 27.3 上用独立的小程序确认，结论写在前面的对应章节：

- 文字颜色可以在绘制时指定，描边需要改用绘制环境的文字模式。
- 负字距可以准确收窄全角标点，光标位置需要自己换算。
- 系统的断行接口遵守避头尾规则，区域设置应当固定为英文。
- 英文断词接口可以使用。
- PDF 的链接区域不受变换矩阵影响，中文书签可以正常写入和读取。
- MathJax 4 可以在 JavaScriptCore 中同步运行，并按宽度换行。

断行规则只用一段包含常见标点的中文、日文和英文混排文字验证过，实现段落排版时，要在测试中覆盖完整的标点列表。
