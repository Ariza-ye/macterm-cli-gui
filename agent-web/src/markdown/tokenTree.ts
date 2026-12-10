import { h, type ComponentChildren } from "preact";
import type { Token } from "markdown-it";

const allowedTags = new Set([
  "p", "h1", "h2", "h3", "h4", "h5", "h6",
  "strong", "em", "s", "blockquote",
  "ul", "ol", "li",
  "table", "thead", "tbody", "tr", "th", "td",
]);

export type CodeBlockRenderer = (props: { code: string; info: string; complete: boolean; copy: string }) => ComponentChildren;
export type MathRenderer = (props: {
  tex: string;
  displayMode: boolean;
  complete: boolean;
  unclosed: boolean;
}) => ComponentChildren;

function formatFileLinkTitle(href: string): string {
  const withoutScheme = href.replace(/^file:\/\//i, "");
  const hashIndex = withoutScheme.indexOf("#");
  const rawPath = hashIndex >= 0 ? withoutScheme.slice(0, hashIndex) : withoutScheme;
  const fragment = hashIndex >= 0 ? withoutScheme.slice(hashIndex) : "";
  try {
    return `${decodeURIComponent(rawPath)}${fragment}`;
  } catch {
    return `${rawPath}${fragment}`;
  }
}

export function renderTokens(
  tokens: Token[],
  complete: boolean,
  copy: string,
  renderCodeBlock: CodeBlockRenderer,
  renderMath?: MathRenderer,
): ComponentChildren {
  let position = 0;
  function children(nested = false): ComponentChildren[] {
    const result: ComponentChildren[] = [];
    while (position < tokens.length) {
      const token = tokens[position++];
      if (token.nesting === -1) {
        if (nested) break;
        continue;
      }
      if (token.type === "inline") {
        result.push(renderTokens(token.children ?? [], complete, copy, renderCodeBlock, renderMath));
      } else if (token.type === "fence" || token.type === "code_block") {
        result.push(renderCodeBlock({ code: token.content, info: token.info, complete, copy }));
      } else if (token.type === "math_block" || token.type === "math_inline") {
        const displayMode = token.type === "math_block";
        const unclosed = Boolean(token.meta?.unclosed);
        result.push(renderMath ? renderMath({ tex: token.content, displayMode, complete, unclosed }) : token.content);
      } else if (token.type === "code_inline") {
        result.push(h("code", null, token.content));
      } else if (token.type === "softbreak") {
        result.push("\n");
      } else if (token.type === "hardbreak") {
        result.push(h("br", null));
      } else if (token.type === "hr") {
        result.push(h("hr", null));
      } else if (token.type === "image") {
        result.push(token.content);
      } else if (token.nesting === 1) {
        const content = children(true);
        if (token.tag === "a") {
          const href = String(token.attrGet("href") ?? "");
          if (/^https?:\/\//i.test(href)) {
            result.push(h("a", { href, rel: "noreferrer noopener" }, content));
          } else if (/^file:\/\/\//i.test(href)) {
            result.push(h("a", {
              class: "file-link",
              role: "button",
              tabIndex: 0,
              "data-file-url": href,
              title: formatFileLinkTitle(href),
            }, content));
          } else {
            result.push(content);
          }
        } else if (allowedTags.has(token.tag)) {
          const attrs: Record<string, unknown> = {};
          if (token.tag === "ol" && token.attrGet("start")) attrs.start = Number(token.attrGet("start"));
          const alignment = String(token.attrGet("style") ?? "").match(/^text-align:(left|center|right)$/)?.[1];
          if (alignment) attrs.style = { textAlign: alignment };
          const element = h(token.tag, attrs, content);
          result.push(token.tag === "table" ? h("div", { class: "table-scroll", tabIndex: 0 }, element) : element);
        } else result.push(content);
      } else result.push(token.content);
    }
    return result;
  }
  return children();
}
