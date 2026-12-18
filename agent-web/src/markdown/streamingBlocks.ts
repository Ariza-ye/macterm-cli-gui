import MarkdownIt, { type Token } from "markdown-it";
import { mathPlugin } from "./mathPlugin.ts";

export function isAllowedLink(href: string): boolean {
  return /^https?:\/\//i.test(href) || /^file:\/\/\//i.test(href);
}

export const markdown = new MarkdownIt({ html: false, linkify: true, typographer: false }).use(mathPlugin);
const normalizeLink = markdown.normalizeLink.bind(markdown);

// 将 Codex 的本地绝对路径交给已有的文件链接处理流程，排除以双斜杠开头的网络地址。
markdown.normalizeLink = (href: string) =>
  normalizeLink(href.startsWith("/") && !href.startsWith("//") ? "file://" + href : href);
markdown.validateLink = isAllowedLink;

export interface MarkdownBlock {
  key: number;
  tokens: Token[];
  sealed: boolean;
}

export class StreamingBlocks {
  private prefix = "";
  private completed: MarkdownBlock[] = [];
  private environment = {};

  update(source: string): MarkdownBlock[] {
    if (!source.startsWith(this.prefix)) {
      this.prefix = "";
      this.completed = [];
      this.environment = {};
    }
    const tail = source.slice(this.prefix.length);
    const tokens = markdown.parse(tail, this.environment);
    const starts = tokens.flatMap((token, index) =>
      token.level === 0 && token.map && token.nesting !== -1 ? [{ index, line: token.map[0] }] : []);
    const blocks = starts.map((start, index): MarkdownBlock => ({
      key: this.completed.length + index,
      tokens: tokens.slice(start.index, starts[index + 1]?.index ?? tokens.length),
      sealed: index < starts.length - 1,
    }));
    const result = [...this.completed, ...blocks];
    if (blocks.length > 1) {
      this.completed.push(...blocks.slice(0, -1));
      const lines = tail.match(/[^\n]*\n|[^\n]+$/g) ?? [];
      const cut = lines.slice(0, starts[starts.length - 1].line).join("").length;
      this.prefix += tail.slice(0, cut);
    }
    return result;
  }
}
