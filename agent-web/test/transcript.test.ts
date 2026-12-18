import assert from "node:assert/strict";
import { test } from "node:test";
import katex from "katex";
import { markdown, StreamingBlocks } from "../src/markdown/streamingBlocks.ts";

(globalThis as any).window = {};
const { TranscriptStore } = await import("../src/bridge/hostBridge.ts");
const { computeStickyQuestion, groupRows, readAnchor, restoreAnchor } = await import("../src/components/transcriptState.ts");
const { renderTokens } = await import("../src/markdown/tokenTree.ts");

function collectVNodes(node: any, out: any[] = []): any[] {
  if (node == null || typeof node === "boolean" || typeof node === "string" || typeof node === "number") {
    return out;
  }
  if (Array.isArray(node)) {
    for (const item of node) collectVNodes(item, out);
    return out;
  }
  if (typeof node === "object" && "type" in node) {
    out.push(node);
    if (node.props?.children !== undefined) collectVNodes(node.props.children, out);
  }
  return out;
}

test("raw HTML, scripts, remote images, and dangerous links remain inert", () => {
  const html = markdown.render('<script>alert(1)</script>\n\n<img src="https://example.com/track" onerror="alert(1)">\n\n[bad](javascript:alert(1))\n\n[remote-file](file://evil.example/etc/passwd)');
  assert.ok(!html.includes("<script>"));
  assert.ok(!html.includes("<img"));
  assert.ok(!html.includes('href="javascript:'));
  assert.ok(!html.includes('href="file://evil.example'));
  assert.ok(html.includes("&lt;script&gt;"));
});

// 覆盖 Codex 回复里的尖括号路径、普通绝对路径和不能转成本地文件的地址。
test("Codex absolute paths use the local file action", () => {
  const source = [
    "[打开 DMG 安装包（31.8 MB）](</Users/demo/build/Macterm-arm64.dmg>)",
    "[源码](</Users/demo/项目 A/Order.swift#L10-L20>)",
    "[文档](/tmp/Read%20Me.md)",
    "[远端](//example.com/share) [相对路径](./README.md)",
    "`[示例](/tmp/example.md)`",
  ].join("\n\n");
  const tree = renderTokens(markdown.parse(source, {}), true, "Copy", () => null);
  const links = collectVNodes(tree).filter(node => node.props.class === "file-link");
  assert.deepEqual(links.map(node => node.props["data-file-url"]), [
    "file:///Users/demo/build/Macterm-arm64.dmg",
    "file:///Users/demo/%E9%A1%B9%E7%9B%AE%20A/Order.swift#L10-L20",
    "file:///tmp/Read%20Me.md",
  ]);
  assert.ok(links.every(node => node.props.href === undefined));
  assert.equal(links[1].props.title, "/Users/demo/项目 A/Order.swift#L10-L20");
});

test("completed blocks retain their identity while an open code fence grows", () => {
  const stream = new StreamingBlocks();
  const first = stream.update("# Heading\n\nA paragraph.\n\n```swift\nlet value = 1");
  const next = stream.update("# Heading\n\nA paragraph.\n\n```swift\nlet value = 123\n```\n\nDone.");
  assert.equal(first[0], next[0]);
  assert.equal(first[1], next[1]);
  assert.equal(next[2].tokens[0].type, "fence");
  assert.equal(next[2].tokens[0].content, "let value = 123\n");
  assert.equal(next[3].tokens[0].type, "paragraph_open");
});

test("a source rewrite discards cached blocks", () => {
  const stream = new StreamingBlocks();
  const first = stream.update("# Old\n\nOld text.");
  const next = stream.update("# New\n\nNew text.");
  assert.notEqual(first[0], next[0]);
  assert.equal(next[0].tokens[1].content, "New");
});

test("a growing table remains in the active block", () => {
  const stream = new StreamingBlocks();
  stream.update("Intro.\n\n| A | B |\n|---|---|\n| 1 | 2 |");
  const next = stream.update("Intro.\n\n| A | B |\n|---|---|\n| 1 | 2 |\n| 3 | 4 |\n");
  assert.equal(next.length, 2);
  assert.equal(next[1].tokens[0].type, "table_open");
  assert.equal(next[1].sealed, false);
  assert.equal(next[1].tokens.filter(token => token.type === "tr_open").length, 3);
});

const row = (id: string, text = id) => ({ id, text, kind: "assistant" as const, revision: 1, attachments: [] });
const batch = (type: any, seq: number, generation: number, payload: any, instanceId = "page") => ({
  type, seq, sessionGeneration: generation, payload, instanceId,
});

test("stale pages, generations, and out-of-order batches cannot replace current content", () => {
  const store = new TranscriptStore("page", () => {});
  assert.equal(store.receive(batch("snapshot", 1, 1, { rows: [row("a")] })), true);
  assert.equal(store.receive(batch("snapshot", 2, 2, { rows: [row("b")] })), true);
  assert.equal(store.receive(batch("snapshot", 3, 1, { rows: [row("old")] })), false);
  assert.equal(store.receive(batch("rowUpsert", 4, 2, { rows: [row("wrong")] }, "expired")), false);
  assert.equal(store.receive(batch("rowUpsert", 1, 2, { rows: [row("unordered")] })), false);
  assert.equal(store.receive(batch("rowUpsert", 5, 3, { rows: [row("premature")] })), false);
  assert.deepEqual(store.model.rows.map(row => row.id), ["b"]);
});

test("optimistic rows are replaced while unchanged history retains its identity", () => {
  const store = new TranscriptStore("page", () => {});
  const history = row("history");
  store.receive(batch("snapshot", 1, 1, { rows: [history, row("optimistic")] }));
  store.receive(batch("rowUpsert", 2, 1, { rows: [row("echo")], removedRowIds: ["optimistic"], order: ["history", "echo"] }));
  assert.deepEqual(store.model.rows.map(row => row.id), ["history", "echo"]);
  assert.equal(store.model.rows[0], history);
});

test("scrollToBottom increments scroll token for the active generation and rejects stale generations", () => {
  const store = new TranscriptStore("page", () => {});
  store.receive(batch("snapshot", 1, 2, { rows: [row("a")] }));
  assert.equal(store.model.scrollToBottomToken, 0);
  assert.equal(store.receive(batch("scrollToBottom", 2, 1, {})), false);
  assert.equal(store.model.scrollToBottomToken, 0);
  assert.equal(store.receive(batch("scrollToBottom", 3, 2, {})), true);
  assert.equal(store.model.scrollToBottomToken, 1);
});

test("renderTokens blocks dangerous HTML, remote images, and unsafe links while preserving safe tables, web links, and local file links", () => {
  const source = [
    '<script>alert(1)</script><iframe src="https://evil.example"></iframe>',
    '<img src="https://evil.example/x.png" onerror="alert(1)">',
    "![remote](https://evil.example/pic.png)",
    "[bad-js](javascript:alert(1)) [bad-remote-file](file://evil.example/etc/passwd) [local-file](file:///Users/demo/福建海丝-boot/Order.java#L137-L160) [good](https://example.com/docs)",
    "",
    "| Col A | Col B |",
    "| :--- | ---: |",
    "| 1 | 2 |",
  ].join("\n");
  const tokens = markdown.parse(source, {});
  const tree = renderTokens(tokens, true, "Copy", ({ code, info }) => ({ type: "code-block", props: { code, info } }) as any);
  const vnodes = collectVNodes(tree);
  const tagNames = vnodes.map(node => (typeof node.type === "string" ? node.type : node.type?.name));
  assert.ok(!tagNames.includes("script"));
  assert.ok(!tagNames.includes("iframe"));
  assert.ok(!tagNames.includes("img"));
  const hrefAnchors = vnodes.filter(node => node.type === "a" && node.props.href !== undefined);
  assert.ok(hrefAnchors.length >= 1);
  assert.ok(hrefAnchors.every(node => /^https?:\/\//i.test(node.props.href)));
  assert.ok(hrefAnchors.every(node => node.props.rel === "noreferrer noopener"));
  assert.ok(hrefAnchors.some(node => node.props.href === "https://example.com/docs"));
  const fileLinks = vnodes.filter(node => node.type === "a" && node.props.class === "file-link");
  assert.equal(fileLinks.length, 1);
  assert.equal(fileLinks[0].props.href, undefined);
  assert.equal(fileLinks[0].props.role, "button");
  assert.equal(
    fileLinks[0].props["data-file-url"],
    "file:///Users/demo/%E7%A6%8F%E5%BB%BA%E6%B5%B7%E4%B8%9D-boot/Order.java#L137-L160",
  );
  assert.equal(fileLinks[0].props.title, "/Users/demo/福建海丝-boot/Order.java#L137-L160");
  const tableWrappers = vnodes.filter(node => node.type === "div" && node.props.class === "table-scroll");
  assert.equal(tableWrappers.length, 1);
  const alignedTh = vnodes.filter(node => node.type === "th" && node.props.style?.textAlign);
  assert.deepEqual(alignedTh.map(node => node.props.style.textAlign), ["left", "right"]);
});

test("groupRows merges adjacent tool rows and separates non-tool messages", () => {
  const grouped = groupRows([
    { id: "u1", kind: "user", text: "hi", revision: 1, attachments: [] },
    { id: "t1", kind: "tool", text: "out1", name: "Read", status: "completed", revision: 1, attachments: [] },
    { id: "t2", kind: "tool", text: "out2", name: "Edit", status: "running", revision: 1, attachments: [] },
    { id: "a1", kind: "assistant", text: "done", revision: 1, attachments: [] },
    { id: "t3", kind: "tool", text: "out3", name: "Bash", status: "completed", revision: 1, attachments: [] },
  ]);
  assert.equal(grouped.length, 4);
  assert.equal(grouped[0].tool, false);
  assert.equal(grouped[1].tool, true);
  assert.deepEqual(grouped[1].rows.map(item => item.id), ["t1", "t2"]);
  assert.equal(grouped[2].tool, false);
  assert.equal(grouped[3].tool, true);
  assert.deepEqual(grouped[3].rows.map(item => item.id), ["t3"]);
});

test("readAnchor and restoreAnchor preserve reading offset across layout shifts", () => {
  const makeRowEl = (id: string, getTop: () => number, height: number) => ({
    dataset: { rowId: id },
    getBoundingClientRect: () => ({ top: getTop(), bottom: getTop() + height }),
  });
  let scrollTop = 120;
  const rows = [
    makeRowEl("r1", () => 0 - scrollTop, 100),
    makeRowEl("r2", () => 100 - scrollTop, 100),
    makeRowEl("r3", () => 200 - scrollTop, 100),
  ];
  const viewport: any = {
    scrollHeight: 600,
    get scrollTop() { return scrollTop; },
    set scrollTop(value: number) { scrollTop = value; },
    getBoundingClientRect: () => ({ top: 0, bottom: 300 }),
    querySelectorAll: () => rows,
  };
  const anchor = readAnchor(viewport, ["t1"], false);
  assert.equal(anchor.anchorRowId, "r2");
  assert.equal(anchor.anchorOffsetPx, -20);
  assert.deepEqual(anchor.expandedToolGroupIds, ["t1"]);

  // Simulate prepending 250px of earlier history above r2.
  const shiftedRows = [
    makeRowEl("r0", () => 0 - scrollTop, 250),
    makeRowEl("r1", () => 250 - scrollTop, 100),
    makeRowEl("r2", () => 350 - scrollTop, 100),
  ];
  viewport.querySelectorAll = () => shiftedRows;
  restoreAnchor(viewport, anchor);
  assert.equal(scrollTop, 370);
  assert.equal(shiftedRows[2].getBoundingClientRect().top, -20);

  restoreAnchor(viewport, { ...anchor, followsBottom: true });
  assert.equal(scrollTop, 600);
});

test("streaming 2500+ character multi-block reply keeps all sealed blocks stable", () => {
  const sections = [
    "# 架构分析与优化方案\n\n第一段包含中文说明和 `inlineCode` 标记，用于测试多段落流式输出。\n\n",
    "```swift\nstruct Metric {\n    let name: String\n    let value: Double\n}\n```\n\n",
    "| 阶段 | 目标 | 状态 |\n| --- | --- | --- |\n| Phase 1 | 双窗口隔离 | 完成 |\n| Phase 2 | 流式增量解析 | 完成 |\n\n",
    "```typescript\nexport function stableSum(values: number[]): number {\n  return values.reduce((acc, item) => acc + item, 0);\n}\n```\n\n",
    "这是一段较长的总结段落。".repeat(200),
  ];
  const full = sections.join("");
  assert.ok(full.length > 2000);
  const stream = new StreamingBlocks();
  let previousSealed: any[] = [];
  for (let offset = 32; offset <= full.length; offset += 32) {
    const blocks = stream.update(full.slice(0, offset));
    for (let i = 0; i < previousSealed.length; i += 1) {
      assert.equal(blocks[i], previousSealed[i], `sealed block ${i} changed at offset ${offset}`);
    }
    previousSealed = blocks.filter(block => block.sealed);
  }
  const finalBlocks = stream.update(full);
  assert.ok(finalBlocks.length >= 5);
  for (let i = 0; i < previousSealed.length; i += 1) {
    assert.equal(finalBlocks[i], previousSealed[i]);
  }
});

test("math plugin parses inline and display formulas while preserving currency and code spans", () => {
  const source = [
    "## 2. 对有质量物体，加速到 $c$ 的代价是无穷大",
    "",
    "牛顿力学的 $E_k = \\frac{1}{2}mv^2$ 和速度直接相加 $v_1 + v_2$，从 $0.99c$ 到 $0.999c$。",
    "$$E_k = (\\gamma - 1)m_0 c^2, \\quad \\gamma = \\frac{1}{\\sqrt{1 - \\frac{v^2}{c^2}}}$$",
    "",
    "行内括号公式 \\(a_1 + b_2 = c_3\\) 与多行公式：",
    "",
    "$$",
    "\\int_0^\\infty e^{-x^2}\\,dx = \\frac{\\sqrt{\\pi}}{2}",
    "$$",
    "",
    "\\[",
    "E = mc^2",
    "\\]",
    "",
    "价格是 $5 到 $10，无空格$5到$10，混合 $5 and $x^2$，转义 \\$100，代码 `$y$` 和 `\\(z\\)`，方括号 \\[not math]。",
  ].join("\n");

  const tokens = markdown.parse(source, {});
  const renderedMath: Array<{ tex: string; displayMode: boolean; unclosed: boolean }> = [];
  const tree = renderTokens(
    tokens,
    true,
    "Copy",
    ({ code, info }) => ({ type: "code-block", props: { code, info } }) as any,
    ({ tex, displayMode, unclosed }) => {
      renderedMath.push({ tex, displayMode, unclosed });
      return { type: displayMode ? "math-block" : "math-inline", props: { tex, displayMode, unclosed } } as any;
    },
  );

  const inlineTex = renderedMath.filter(item => !item.displayMode).map(item => item.tex);
  const blockTex = renderedMath.filter(item => item.displayMode).map(item => item.tex);
  assert.deepEqual(inlineTex, [
    "c",
    "E_k = \\frac{1}{2}mv^2",
    "v_1 + v_2",
    "0.99c",
    "0.999c",
    "a_1 + b_2 = c_3",
    "x^2",
  ]);
  assert.deepEqual(blockTex, [
    "E_k = (\\gamma - 1)m_0 c^2, \\quad \\gamma = \\frac{1}{\\sqrt{1 - \\frac{v^2}{c^2}}}",
    "\\int_0^\\infty e^{-x^2}\\,dx = \\frac{\\sqrt{\\pi}}{2}",
    "E = mc^2",
  ]);
  assert.ok(renderedMath.every(item => item.unclosed === false));

  const vnodes = collectVNodes(tree);
  const codeTexts = vnodes.filter(node => node.type === "code").map(node => node.props.children);
  assert.deepEqual(codeTexts, ["$y$", "\\(z\\)"]);
});

test("streaming unclosed multi-line math block stays single pending block until closed", () => {
  const stream = new StreamingBlocks();
  const step1 = stream.update("Intro.\n\n$$\nE_k = (\\gamma - 1)m_0 c^2");
  assert.equal(step1.length, 2);
  assert.equal(step1[0].sealed, true);
  assert.equal(step1[1].sealed, false);
  assert.equal(step1[1].tokens[0].type, "math_block");
  assert.equal(step1[1].tokens[0].meta.unclosed, true);

  const step2 = stream.update("Intro.\n\n$$\nE_k = (\\gamma - 1)m_0 c^2\n$$\n\nAfter.");
  assert.equal(step2[0], step1[0]);
  assert.equal(step2.length, 3);
  assert.equal(step2[1].sealed, true);
  assert.equal(step2[1].tokens[0].type, "math_block");
  assert.equal(step2[1].tokens[0].meta.unclosed, false);
  assert.equal(step2[1].tokens[0].content, "E_k = (\\gamma - 1)m_0 c^2");
  assert.equal(step2[2].tokens[0].type, "paragraph_open");
});

test("katex renders formulas safely with trust disabled and tolerates broken syntax", () => {
  const options = {
    throwOnError: false,
    strict: "ignore" as const,
    trust: false,
    maxSize: 100,
    maxExpand: 1000,
  };
  const displayHtml = katex.renderToString(
    "E_k = (\\gamma - 1)m_0 c^2, \\quad \\gamma = \\frac{1}{\\sqrt{1 - \\frac{v^2}{c^2}}}",
    { ...options, displayMode: true },
  );
  assert.ok(displayHtml.includes("katex-display"));
  assert.ok(displayHtml.includes("katex-html"));
  assert.ok(displayHtml.includes("katex-mathml"));

  const untrustedHtml = katex.renderToString("\\href{javascript:alert(1)}{click}", options);
  assert.ok(!/<a[\s>]/i.test(untrustedHtml));
  assert.ok(!untrustedHtml.includes("href="));

  const brokenHtml = katex.renderToString("\\frac{1}{", options);
  assert.ok(brokenHtml.length > 0);
});

test("computeStickyQuestion pins current question, pushes smoothly for next, and handles tall prompts", () => {
  const makeUser = (id: string, top: number, height: number) => ({
    dataset: { stickyQuestionId: id },
    getBoundingClientRect: () => ({ top, bottom: top + height, height }),
  });

  // Before scrolling past the first question.
  assert.deepEqual(
    computeStickyQuestion(0, [makeUser("u1", 24, 48), makeUser("u2", 520, 48)], 56, 8, 96),
    { rowId: null, offsetY: 0 },
  );

  // First short question reaches the top inset and locks in.
  assert.deepEqual(
    computeStickyQuestion(0, [makeUser("u1", 8, 48), makeUser("u2", 500, 48)], 56, 8, 96),
    { rowId: "u1", offsetY: 0 },
  );
  assert.deepEqual(
    computeStickyQuestion(0, [makeUser("u1", -320, 48), makeUser("u2", 180, 48)], 56, 8, 96),
    { rowId: "u1", offsetY: 0 },
  );

  // Next question approaches the pinned bar bottom edge (56 + 8 = 64px) and pushes u1 upward.
  assert.deepEqual(
    computeStickyQuestion(0, [makeUser("u1", -460, 48), makeUser("u2", 34, 48)], 56, 8, 96),
    { rowId: "u1", offsetY: -30 },
  );

  // Next short question crosses top inset and takes over immediately.
  assert.deepEqual(
    computeStickyQuestion(0, [makeUser("u1", -492, 48), makeUser("u2", 8, 48)], 56, 8, 96),
    { rowId: "u2", offsetY: 0 },
  );

  // Tall next question pushes u1 away, stays unpinned while visible, then pins once its bottom passes barHeight.
  assert.deepEqual(
    computeStickyQuestion(0, [makeUser("u1", -500, 48), makeUser("u2", 4, 200)], 56, 8, 96),
    { rowId: null, offsetY: 0 },
  );
  assert.deepEqual(
    computeStickyQuestion(0, [makeUser("u1", -600, 48), makeUser("u2", -96, 200)], 56, 8, 96),
    { rowId: null, offsetY: 0 },
  );
  assert.deepEqual(
    computeStickyQuestion(0, [makeUser("u1", -660, 48), makeUser("u2", -144, 200)], 56, 8, 96),
    { rowId: "u2", offsetY: 0 },
  );
});
