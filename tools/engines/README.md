# engines

`engines.ts` is the formula and diagram engine the Markdown component runs in JavaScriptCore: MathJax turns TeX into
SVG, pele turns Mermaid into SVG, and the component draws that SVG itself. `npm install && npm run build` writes
`Sources/MarkdownUI/Assets/engines.js` and the licences of what it bundles (`THIRD-PARTY-NOTICES.txt`).

MathJax draws with its TeX font (`tex-font.ts`), whose glyphs are all in the bundle: its default font loads some of them
as they are asked for, which JavaScriptCore cannot do. That font gives a delimiter's sizes as measured from its glyphs
(1.198 for the first size over the text's); `tex-font.ts` puts back the sizes TeX asks for (1.2), without which `\big(`
and an inline `\binom` would take the next size up.
