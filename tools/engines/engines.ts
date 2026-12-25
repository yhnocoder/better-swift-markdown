// The formula and diagram engines, run in JavaScriptCore (no DOM, no WebKit): MathJax turns TeX into SVG, pele
// turns Mermaid into SVG, and the native renderer draws that SVG itself (MarkdownUI). Exposed as
// globalThis.engines; text the SVG holds is measured by the host through globalThis.measureText(text, sizePx), so widths
// are the native font's
import { mathjax } from "@mathjax/src/js/mathjax.js";
import { TeX } from "@mathjax/src/js/input/tex.js";
import { SVG } from "@mathjax/src/js/output/svg.js";
import { liteAdaptor } from "@mathjax/src/js/adaptors/liteAdaptor.js";
import { RegisterHTMLHandler } from "@mathjax/src/js/handlers/html.js";
import { SerializedMmlVisitor } from "@mathjax/src/js/core/MmlTree/SerializedMmlVisitor.js";
import type { MmlNode } from "@mathjax/src/js/core/MmlTree/MmlNode.js";
import { STATE } from "@mathjax/src/js/core/MathItem.js";
import "@mathjax/src/js/input/tex/base/BaseConfiguration.js";
import "@mathjax/src/js/input/tex/action/ActionConfiguration.js";
import "@mathjax/src/js/input/tex/ams/AmsConfiguration.js";
import "@mathjax/src/js/input/tex/amscd/AmsCdConfiguration.js";
import "@mathjax/src/js/input/tex/bbox/BboxConfiguration.js";
import "@mathjax/src/js/input/tex/boldsymbol/BoldsymbolConfiguration.js";
import "@mathjax/src/js/input/tex/braket/BraketConfiguration.js";
import "@mathjax/src/js/input/tex/bussproofs/BussproofsConfiguration.js";
import "@mathjax/src/js/input/tex/cancel/CancelConfiguration.js";
import "@mathjax/src/js/input/tex/cases/CasesConfiguration.js";
import "@mathjax/src/js/input/tex/centernot/CenternotConfiguration.js";
import "@mathjax/src/js/input/tex/color/ColorConfiguration.js";
import "@mathjax/src/js/input/tex/colortbl/ColortblConfiguration.js";
import "@mathjax/src/js/input/tex/configmacros/ConfigMacrosConfiguration.js";
import "@mathjax/src/js/input/tex/empheq/EmpheqConfiguration.js";
import "@mathjax/src/js/input/tex/enclose/EncloseConfiguration.js";
import "@mathjax/src/js/input/tex/extpfeil/ExtpfeilConfiguration.js";
import "@mathjax/src/js/input/tex/gensymb/GensymbConfiguration.js";
import "@mathjax/src/js/input/tex/html/HtmlConfiguration.js";
import "@mathjax/src/js/input/tex/mathtools/MathtoolsConfiguration.js";
import "@mathjax/src/js/input/tex/mhchem/MhchemConfiguration.js";
import "@mathjax/src/js/input/tex/newcommand/NewcommandConfiguration.js";
import "@mathjax/src/js/input/tex/noerrors/NoErrorsConfiguration.js";
import "@mathjax/src/js/input/tex/tagformat/TagFormatConfiguration.js";
import "@mathjax/src/js/input/tex/textcomp/TextcompConfiguration.js";
import "@mathjax/src/js/input/tex/textmacros/TextMacrosConfiguration.js";
import "@mathjax/src/js/input/tex/unicode/UnicodeConfiguration.js";
import "@mathjax/src/js/input/tex/upgreek/UpgreekConfiguration.js";
import "@mathjax/src/js/input/tex/verb/VerbConfiguration.js";
import { render as pele } from "pele";

declare const measureText: (text: string, size: number) => number;

const adaptor = liteAdaptor();
RegisterHTMLHandler(adaptor);
// text MathJax has no glyphs for (Chinese in \text{…}): its width measured by the host at the size the SVG writes,
// in em of the formula as MathJax asks (nodeSize(node, 1000, true) → width / 1000)
adaptor.nodeSize = (node: unknown, em = 1) => {
  const text = adaptor.textContent(node as never);
  const size = parseFloat(adaptor.getAttribute(node as never, "font-size") ?? "1000") || 1000;
  return [measureText(text, size) / em, 0];
};
// autoload and require load packages asynchronously, which a synchronous engine cannot wait for;
// noundefined draws an unknown command in red instead of failing: KaTeX (the web's) fails, and the editor explains it
const packages = [
  "base",
  "action",
  "ams",
  "amscd",
  "bbox",
  "boldsymbol",
  "braket",
  "bussproofs",
  "cancel",
  "cases",
  "centernot",
  "color",
  "colortbl",
  "configmacros",
  "empheq",
  "enclose",
  "extpfeil",
  "gensymb",
  "html",
  "mathtools",
  "mhchem",
  "newcommand",
  "noerrors",
  "tagformat",
  "textcomp",
  "textmacros",
  "unicode",
  "upgreek",
  "verb",
];

const narrowestContainer = 0.1;
const emPx = 16;
const exPx = 8;

type InputFilter = { math: { display: boolean }; data: { root: MmlNode } };

function ignoreInlineLineBreaks({ math, data }: InputFilter) {
  if (math.display) return;
  data.root.walkTree((node: MmlNode) => {
    if (node.isKind("mspace") && node.attributes.get("linebreak") === "newline") {
      node.attributes.set("linebreak", "auto");
    }
  });
}

type Doc = ReturnType<typeof mathjax.document>;
type Overflow = "overflow" | "linebreak";
const docs = new Map<string, Doc>();
/** a document per preamble: its \newcommand and \def lines are read once into it */
function docFor(preamble: string, displayOverflow: Overflow = "overflow"): Doc {
  const key = displayOverflow + preamble;
  let d = docs.get(key);
  if (d) return d;
  const tex = new TeX({
    packages,
    // no automatic numbers, and \tag is taken off by the native layout (MathTag): a labelled row makes MathJax lay the
    // formula out 100 % wide around the tag, which has no size to draw at
    tags: "none",
    formatError: (_jax: unknown, err: Error) => {
      throw err;
    },
  });
  tex.postFilters.add(ignoreInlineLineBreaks);
  const svg = new SVG({ fontCache: "none", displayOverflow, linebreaks: { inline: false } });
  d = mathjax.document("", { InputJax: tex, OutputJax: svg });
  if (preamble.trim()) {
    try {
      d.convert(preamble, { display: false });
    } catch {
      // a preamble that does not read leaves its definitions out; the formulas that use them report it
    }
  }
  if (docs.size > 8) docs.clear();
  docs.set(key, d);
  return d;
}

function svgOf(src: string, display: boolean, doc: Doc, containerWidth: number): string {
  return adaptor.innerHTML(doc.convert(src, { display, em: emPx, ex: exPx, containerWidth }));
}

(globalThis as Record<string, unknown>).engines = {
  /** TeX → the SVG MathJax makes, or { error } */
  tex(src: string, display: boolean, preamble: string, lineWidthEm: number | null): { svg?: string; error?: string } {
    try {
      if (lineWidthEm === null) return { svg: svgOf(src, display, docFor(preamble), narrowestContainer) };
      const broken = docFor(preamble, "linebreak");
      const xHeightEm = (broken.outputJax as InstanceType<typeof SVG>).font.params.x_height;
      const container = (lineWidthEm * exPx) / xHeightEm;
      const svg = svgOf(src, display, broken, container);
      const fillsItsLine = !/^<svg[^>]* viewBox=/.test(svg);
      return { svg: fillsItsLine ? svgOf(src, display, docFor(preamble), container) : svg };
    } catch (e) {
      return { error: String((e as Error).message ?? e) };
    }
  },
  /** TeX → the text it shows (its MathML's characters, no tags), or null when it does not typeset: what a page's
   *  "shown text + TeX" copy is told apart by (doubled.ts) */
  shown(src: string, preamble: string): string | null {
    try {
      const mml = docFor(preamble).convert(src, { display: false, end: STATE.CONVERT });
      const xml = new SerializedMmlVisitor().visitTree(mml);
      return xml
        .replace(/<annotation[\s\S]*?<\/annotation>/g, "")
        .replace(/<[^>]+>/g, "")
        .replace(/&(#x[0-9a-f]+|#\d+|amp|lt|gt|quot);/gi, (_: string, e: string) =>
          e[0] === "#"
            ? String.fromCodePoint(parseInt(e[1] === "x" ? e.slice(2) : e.slice(1), e[1] === "x" ? 16 : 10))
            : ({ amp: "&", lt: "<", gt: ">", quot: '"' } as Record<string, string>)[e.toLowerCase()],
        )
        .replace(/[\s\u2061-\u2064\u200b]/g, "");
    } catch {
      return null;
    }
  },
  /** Mermaid → { svg, width, height } or { error } */
  mermaid(src: string, fontFamily: string, maxWidth: number | null) {
    try {
      const r = pele(src, {
        measurer: { width: (text: string, size: number) => measureText(text, size) },
        fontFamily,
        ...(maxWidth ? { maxWidth } : {}),
      });
      return { svg: r.svg, width: r.width, height: r.height };
    } catch (e) {
      return { error: String((e as Error).message ?? e) };
    }
  },
};
