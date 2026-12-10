import type { MarkdownIt, StateBlock, StateInline } from "markdown-it";

function isWhitespace(code: number): boolean {
  return code === 0x20 || code === 0x09 || code === 0x0a || code === 0x0d;
}

function isDigit(code: number): boolean {
  return code >= 0x30 && code <= 0x39;
}

function isEscaped(src: string, pos: number): boolean {
  let backslashes = 0;
  for (let index = pos - 1; index >= 0 && src.charCodeAt(index) === 0x5c; index -= 1) {
    backslashes += 1;
  }
  return backslashes % 2 === 1;
}

function findClosingDelimiter(line: string, delimiter: string, from: number): number {
  let pos = from;
  while (pos < line.length) {
    const found = line.indexOf(delimiter, pos);
    if (found < 0) return -1;
    if (!isEscaped(line, found)) return found;
    pos = found + delimiter.length;
  }
  return -1;
}

function parseMathBlock(
  state: StateBlock,
  startLine: number,
  endLine: number,
  silent: boolean,
): boolean {
  if (state.sCount[startLine] - state.blkIndent >= 4) return false;

  const startPos = state.bMarks[startLine] + state.tShift[startLine];
  const lineMax = state.eMarks[startLine];
  if (startPos + 2 > lineMax) return false;

  const first = state.src.charCodeAt(startPos);
  const second = state.src.charCodeAt(startPos + 1);
  let openDelim: string;
  let closeDelim: string;
  if (first === 0x24 && second === 0x24) {
    openDelim = "$$";
    closeDelim = "$$";
  } else if (first === 0x5c && second === 0x5b) {
    openDelim = "\\[";
    closeDelim = "\\]";
  } else {
    return false;
  }

  const firstLine = state.src.slice(startPos + openDelim.length, lineMax);
  const openerOnly = firstLine.trim().length === 0;

  // Single-line display math: $$...$$ or \[...\] with only trailing whitespace.
  if (!openerOnly) {
    const closeIndex = findClosingDelimiter(firstLine, closeDelim, 0);
    if (closeIndex >= 0) {
      if (firstLine.slice(closeIndex + closeDelim.length).trim().length > 0) {
        return false;
      }
      const content = firstLine.slice(0, closeIndex).trim();
      if (content.length === 0) return false;
      if (silent) return true;
      state.line = startLine + 1;
      const token = state.push("math_block", "math", 0);
      token.block = true;
      token.markup = openDelim;
      token.content = content;
      token.map = [startLine, state.line];
      token.meta = { unclosed: false };
      return true;
    }
  }

  // Multi-line display math.
  let nextLine = startLine + 1;
  let foundClosing = false;
  let lastLineContent = "";
  while (nextLine < endLine) {
    const pos = state.bMarks[nextLine] + state.tShift[nextLine];
    const max = state.eMarks[nextLine];
    if (pos < max && state.tShift[nextLine] < state.blkIndent) break;

    const line = state.src.slice(pos, max);
    if (!openerOnly && line.trim().length === 0) {
      return false;
    }

    const closeIndex = findClosingDelimiter(line, closeDelim, 0);
    if (closeIndex >= 0 && line.slice(closeIndex + closeDelim.length).trim().length === 0) {
      lastLineContent = line.slice(0, closeIndex);
      foundClosing = true;
      break;
    }
    nextLine += 1;
  }

  if (!foundClosing && !openerOnly) {
    return false;
  }
  if (silent) return true;

  const lines: string[] = [];
  if (!openerOnly) lines.push(firstLine);
  for (let lineIndex = startLine + 1; lineIndex < nextLine; lineIndex += 1) {
    const pos = state.bMarks[lineIndex] + state.tShift[lineIndex];
    const max = state.eMarks[lineIndex];
    lines.push(state.src.slice(pos, max));
  }
  if (foundClosing && lastLineContent.trim().length > 0) {
    lines.push(lastLineContent);
  }

  state.line = foundClosing ? nextLine + 1 : endLine;
  const token = state.push("math_block", "math", 0);
  token.block = true;
  token.markup = openDelim;
  token.content = lines.join("\n").trim();
  token.map = [startLine, state.line];
  token.meta = { unclosed: !foundClosing };
  return true;
}

function parseInlineBracketMath(state: StateInline, silent: boolean): boolean {
  const start = state.pos;
  const max = state.posMax;
  if (start + 3 >= max || state.src.charCodeAt(start) !== 0x5c) return false;

  const next = state.src.charCodeAt(start + 1);
  let openDelim: string;
  let closeDelim: string;
  if (next === 0x28) {
    openDelim = "\\(";
    closeDelim = "\\)";
  } else if (next === 0x5b) {
    openDelim = "\\[";
    closeDelim = "\\]";
  } else {
    return false;
  }

  let pos = start + 2;
  let closePos = -1;
  while (pos < max - 1) {
    const found = state.src.indexOf(closeDelim, pos);
    if (found < 0 || found >= max - 1) break;
    if (!isEscaped(state.src, found)) {
      closePos = found;
      break;
    }
    pos = found + 2;
  }

  if (closePos < 0) return false;
  const content = state.src.slice(start + 2, closePos).trim();
  if (content.length === 0) return false;

  if (!silent) {
    const token = state.push("math_inline", "math", 0);
    token.markup = openDelim;
    token.content = content;
    token.meta = { displayMode: false };
  }
  state.pos = closePos + 2;
  return true;
}

function parseInlineDollarMath(state: StateInline, silent: boolean): boolean {
  const start = state.pos;
  const max = state.posMax;
  if (start >= max || state.src.charCodeAt(start) !== 0x24) return false;

  // Inline double-dollar: $$...$$ embedded inside a paragraph.
  if (start + 1 < max && state.src.charCodeAt(start + 1) === 0x24) {
    let pos = start + 2;
    let closePos = -1;
    while (pos < max - 1) {
      const found = state.src.indexOf("$$", pos);
      if (found < 0 || found >= max - 1) break;
      if (!isEscaped(state.src, found)) {
        closePos = found;
        break;
      }
      pos = found + 2;
    }

    if (closePos < 0) {
      if (!silent) state.pending += "$$";
      state.pos = start + 2;
      return true;
    }

    const content = state.src.slice(start + 2, closePos).trim();
    if (content.length === 0) {
      if (!silent) state.pending += state.src.slice(start, closePos + 2);
      state.pos = closePos + 2;
      return true;
    }

    if (!silent) {
      const token = state.push("math_inline", "math", 0);
      token.markup = "$$";
      token.content = content;
      token.meta = { displayMode: false };
    }
    state.pos = closePos + 2;
    return true;
  }

  // Single-dollar inline math: $...$ with currency-safe boundary checks.
  if (start + 1 >= max || isWhitespace(state.src.charCodeAt(start + 1))) {
    return false;
  }

  let pos = start + 1;
  while (pos < max) {
    if (state.src.charCodeAt(pos) === 0x24 && !isEscaped(state.src, pos)) {
      const prevChar = state.src.charCodeAt(pos - 1);
      const nextChar = pos + 1 < max ? state.src.charCodeAt(pos + 1) : 0;
      const canClose = !isWhitespace(prevChar) && !isDigit(nextChar);
      if (!canClose) {
        return false;
      }
      const content = state.src.slice(start + 1, pos);
      if (content.trim().length === 0) return false;

      if (!silent) {
        const token = state.push("math_inline", "math", 0);
        token.markup = "$";
        token.content = content;
        token.meta = { displayMode: false };
      }
      state.pos = pos + 1;
      return true;
    }
    pos += 1;
  }

  return false;
}

export function mathPlugin(md: MarkdownIt): void {
  md.block.ruler.before("fence", "math_block", parseMathBlock, {
    alt: ["paragraph", "reference", "blockquote", "list"],
  });
  md.inline.ruler.before("escape", "math_inline_bracket", parseInlineBracketMath);
  md.inline.ruler.after("backticks", "math_inline_dollar", parseInlineDollarMath);
  md.renderer.rules.math_inline = (tokens, idx) => md.utils.escapeHtml(tokens[idx].content);
  md.renderer.rules.math_block = (tokens, idx) => md.utils.escapeHtml(tokens[idx].content);
}
