import { MathJaxTexFont } from "@mathjax/mathjax-tex-font/js/svg.js";

const nominalDelimiterSizes = [1, 1.2, 1.8, 2.4, 3];

type Delimiters = typeof MathJaxTexFont.defaultDelimiters;

function withNominalSizes(delimiters: Delimiters): Delimiters {
  return Object.fromEntries(
    Object.entries(delimiters).map(([character, delimiter]) => [
      character,
      delimiter.sizes?.length === nominalDelimiterSizes.length
        ? { ...delimiter, sizes: nominalDelimiterSizes }
        : delimiter,
    ]),
  );
}

class TexFont extends MathJaxTexFont {
  static defaultDelimiters = withNominalSizes(MathJaxTexFont.defaultDelimiters);
}

export const Font = { fontName: "mathjax-tex", DefaultFont: TexFont };
