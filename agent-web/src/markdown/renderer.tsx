import { h, type ComponentChildren } from "preact";
import { memo } from "preact/compat";
import { useLayoutEffect, useMemo, useRef } from "preact/hooks";
import katex from "katex";
import hljs from "highlight.js/lib/core";
import bash from "highlight.js/lib/languages/bash";
import c from "highlight.js/lib/languages/c";
import cpp from "highlight.js/lib/languages/cpp";
import css from "highlight.js/lib/languages/css";
import diff from "highlight.js/lib/languages/diff";
import go from "highlight.js/lib/languages/go";
import ini from "highlight.js/lib/languages/ini";
import java from "highlight.js/lib/languages/java";
import javascript from "highlight.js/lib/languages/javascript";
import json from "highlight.js/lib/languages/json";
import kotlin from "highlight.js/lib/languages/kotlin";
import markdownLanguage from "highlight.js/lib/languages/markdown";
import objectivec from "highlight.js/lib/languages/objectivec";
import python from "highlight.js/lib/languages/python";
import ruby from "highlight.js/lib/languages/ruby";
import rust from "highlight.js/lib/languages/rust";
import sql from "highlight.js/lib/languages/sql";
import swift from "highlight.js/lib/languages/swift";
import typescript from "highlight.js/lib/languages/typescript";
import xml from "highlight.js/lib/languages/xml";
import yaml from "highlight.js/lib/languages/yaml";
import { post } from "../bridge/hostBridge";
import { StreamingBlocks, type MarkdownBlock } from "./streamingBlocks";
import { renderTokens } from "./tokenTree";

for (const [name, language] of Object.entries({ bash, c, cpp, css, diff, go, ini, java, javascript, json, kotlin, markdown: markdownLanguage, objectivec, python, ruby, rust, sql, swift, typescript, xml, yaml })) {
  hljs.registerLanguage(name, language);
}

function highlighted(code: string, language: string): ComponentChildren {
  if (!hljs.getLanguage(language)) return code;
  const html = hljs.highlight(code, { language, ignoreIllegals: true }).value;
  const document = new DOMParser().parseFromString(html, "text/html");
  const nodes = (parent: Node): ComponentChildren => [...parent.childNodes].map(node => {
    if (node.nodeType === Node.TEXT_NODE) return node.textContent;
    if (!(node instanceof Element) || node.tagName !== "SPAN") return node.textContent;
    const className = [...node.classList].filter(name => /^[\w-]+$/.test(name)).join(" ");
    return h("span", { class: className }, nodes(node));
  });
  return nodes(document.body);
}

function CodeBlock({ code, info, complete, copy }: { code: string; info: string; complete: boolean; copy: string }) {
  const language = info.trim().split(/\s+/)[0].toLowerCase();
  const content = useMemo(() => complete ? highlighted(code, language) : code, [code, language, complete]);
  return <section class="code-block">
    <div class="code-toolbar">
      <span class="code-language">{language || "</>"}</span>
      <button type="button" class="copy-button" onClick={() => post("copyText", { text: code })}>
        <CopyIcon />{copy}
      </button>
    </div>
    <pre tabIndex={0}><code>{content}</code></pre>
  </section>;
}

export function CopyIcon() {
  return <svg width="13" height="13" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6" aria-hidden="true"><rect x="8" y="8" width="12" height="12" rx="2"/><path d="M16 8V4a1 1 0 0 0-1-1H4a1 1 0 0 0-1 1v11a1 1 0 0 0 1 1h4"/></svg>;
}

const KATEX_OPTIONS = {
  throwOnError: false,
  errorColor: "var(--failure)",
  strict: "ignore" as const,
  trust: false,
  maxSize: 100,
  maxExpand: 1000,
};

function renderMathInto(element: HTMLElement, tex: string, displayMode: boolean): void {
  try {
    katex.render(tex, element, { ...KATEX_OPTIONS, displayMode });
  } catch {
    element.textContent = tex;
  }
}

function MathBlock({ tex, complete, unclosed }: { tex: string; complete: boolean; unclosed: boolean }) {
  const pending = unclosed && !complete;
  const hostRef = useRef<HTMLDivElement>(null);
  useLayoutEffect(() => {
    if (!pending && hostRef.current) {
      renderMathInto(hostRef.current, tex, true);
    }
  }, [tex, pending]);
  if (pending) {
    return <div key="pending" class="math-block math-block-pending" tabIndex={0}>{tex}</div>;
  }
  return <div key="rendered" class="math-block" tabIndex={0} ref={hostRef} />;
}

function MathInline({ tex }: { tex: string }) {
  const hostRef = useRef<HTMLSpanElement>(null);
  useLayoutEffect(() => {
    if (hostRef.current) {
      renderMathInto(hostRef.current, tex, false);
    }
  }, [tex]);
  return <span class="math-inline" ref={hostRef} />;
}

const renderCodeBlock = (props: { code: string; info: string; complete: boolean; copy: string }) => <CodeBlock {...props} />;
const renderMath = (props: { tex: string; displayMode: boolean; complete: boolean; unclosed: boolean }) =>
  props.displayMode
    ? <MathBlock tex={props.tex} complete={props.complete} unclosed={props.unclosed} />
    : <MathInline tex={props.tex} />;

const Block = memo(({ block, complete, copy }: { block: MarkdownBlock; complete: boolean; copy: string }) =>
  <div class="markdown-block">{renderTokens(block.tokens, complete, copy, renderCodeBlock, renderMath)}</div>);

export function Markdown({ source, streaming, copy }: { source: string; streaming: boolean; copy: string }) {
  const parser = useRef(new StreamingBlocks());
  const blocks = useMemo(() => parser.current.update(source), [source]);
  return <div class="markdown">{blocks.map(block => <Block key={block.key} block={block} complete={!streaming || block.sealed} copy={copy} />)}</div>;
}
