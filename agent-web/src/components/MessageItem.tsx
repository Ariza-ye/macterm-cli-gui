import { memo } from "preact/compat";
import { useLayoutEffect, useRef, useState } from "preact/hooks";
import type { Row, Status } from "../bridge/protocol";
import { post } from "../bridge/hostBridge";
import { CopyIcon, Markdown } from "../markdown/renderer";

type Strings = Record<string, string>;

function UserMessageText({ rowId, text, strings, onToggle }: {
  rowId: string;
  text: string;
  strings: Strings;
  onToggle?: (expanded: boolean) => void;
}) {
  const [expanded, setExpanded] = useState(false);
  const [overflows, setOverflows] = useState(false);
  const textRef = useRef<HTMLDivElement>(null);

  useLayoutEffect(() => {
    setExpanded(false);
  }, [rowId]);

  useLayoutEffect(() => {
    const el = textRef.current;
    if (!el) return;
    const measure = () => {
      if (!expanded) {
        setOverflows(el.scrollHeight > el.clientHeight + 1);
      }
    };
    measure();
    if (typeof ResizeObserver === "undefined") return;
    const observer = new ResizeObserver(measure);
    observer.observe(el);
    return () => observer.disconnect();
  }, [rowId, text, expanded]);

  const toggle = (next: boolean) => {
    onToggle?.(next);
    setExpanded(next);
  };

  const collapsed = !expanded;
  const canExpand = collapsed && overflows;

  return <>
    <div
      ref={textRef}
      class={`user-text${collapsed ? " is-clamped" : ""}${canExpand ? " is-expandable" : ""}`}
      onClick={() => {
        if (!canExpand) return;
        if (document.getSelection()?.isCollapsed === false) return;
        toggle(true);
      }}
    >
      {text}
    </div>
    {(overflows || expanded) && <div class="user-text-toggle-row">
      <button
        type="button"
        class="user-text-toggle"
        aria-expanded={expanded}
        onClick={() => toggle(!expanded)}
      >
        {expanded ? (strings.showLess || "Show Less") : (strings.showMore || "Show More")}
      </button>
    </div>}
  </>;
}

export const MessageItem = memo(({ row, agentName, strings, streaming, onUserToggle }: {
  row: Row; agentName: string; strings: Strings; streaming: boolean; onUserToggle?: (expanded: boolean) => void;
}) => <article class={`message message-${row.kind}`} data-row-id={row.id} data-message-id={row.id}>
  {row.kind === "assistant" && <div class="message-author"><span class="agent-mark" aria-hidden="true">✳</span><span>{agentName}</span></div>}
  <div class="message-content" data-sticky-question-id={row.kind === "user" ? row.id : undefined}>
    {row.text && (row.kind === "user"
      ? <UserMessageText rowId={row.id} text={row.text} strings={strings} onToggle={onUserToggle} />
      : <Markdown source={row.text} streaming={streaming} copy={strings.copy} />)}
    {row.attachments.length > 0 && <div class="attachment-strip">{row.attachments.map(attachment =>
      <button key={attachment.id} type="button" class={`attachment attachment-${attachment.kind}`}
        title={attachment.name} onClick={() => post("previewAttachment", { rowId: row.id, attachmentId: attachment.id })}>
        {attachment.kind === "image"
          ? <img src={attachment.url} alt={attachment.name} width="160" height="112" loading="lazy" />
          : <span class="file-mark" aria-hidden="true">↗</span>}
        <span class="attachment-caption"><span>{attachment.name}</span><small>{attachment.size}</small></span>
      </button>)}</div>}
  </div>
  {row.text && <div class="message-actions"><button type="button" class="icon-button" aria-label={strings.copyMessage}
    title={strings.copyMessage} onClick={() => post("copyText", { text: row.text })}><CopyIcon /></button></div>}
</article>);

interface ToolGroupProps {
  rows: Row[];
  strings: Strings;
  expanded: boolean;
  onToggle: (id: string, open: boolean) => void;
}

function sameToolGroup(prev: ToolGroupProps, next: ToolGroupProps): boolean {
  if (prev.expanded !== next.expanded || prev.strings !== next.strings || prev.onToggle !== next.onToggle) return false;
  if (prev.rows.length !== next.rows.length) return false;
  for (let index = 0; index < prev.rows.length; index += 1) {
    if (prev.rows[index] !== next.rows[index]) return false;
  }
  return true;
}

export const ToolGroup = memo(({ rows, strings, expanded, onToggle }: ToolGroupProps) => {
  const running = rows.some(row => row.status === "running");
  const failed = rows.some(row => row.status === "failed");
  const status = running ? "running" : failed ? "failed" : "completed";
  const names = [...new Set(rows.map(row => row.name).filter(Boolean))].join(" · ");
  return <details class="tool-group" data-row-id={rows[0].id} open={expanded}
    onToggle={event => { if (event.currentTarget.open !== expanded) onToggle(rows[0].id, event.currentTarget.open); }}>
    <summary class="tool-summary">
      <span class={`status-mark ${status}`} aria-hidden="true">{running ? "◌" : failed ? "!" : "✓"}</span>
      <span class="tool-title">{strings.tools}<span class="tool-count">{rows.length}</span></span>
      <span class="tool-names">{names}</span>
      <span class="disclosure-chevron" aria-hidden="true">›</span>
    </summary>
    <div class="tool-list">{rows.map(row => <details class="tool-item" key={row.id} data-message-id={row.id}>
      <summary><span class={`status-dot ${row.status ?? "completed"}`} aria-label={strings[row.status ?? "completed"]} />
        <span class="tool-name">{row.name || strings.tools}</span>
        <span class="tool-state">{strings[row.status ?? "completed"]}</span><span class="disclosure-chevron" aria-hidden="true">›</span>
      </summary>
      <pre tabIndex={0}>{row.text}</pre>
    </details>)}</div>
  </details>;
}, sameToolGroup);

export function ProgressFooter({ status, strings }: { status: Status; strings: Strings }) {
  if (!(status.isBusy || status.isPendingSend || status.isWaiting || status.hasPendingPermission)) return null;
  const blocked = status.isWaiting || status.hasPendingPermission;
  const label = status.hasPendingPermission ? strings.permission : status.isWaiting ? strings.waiting : status.isPendingSend ? strings.sending : strings.working;
  return <div class={`progress-footer${blocked ? " blocked" : ""}`} role="status">
    {!blocked && <span class="working-dots" aria-hidden="true"><i /><i /><i /></span>}
    {blocked && <span aria-hidden="true">↳</span>}<span>{label}</span>
  </div>;
}

export const StickyQuestionBar = memo(({ row, strings, onJump, onHeightChange }: {
  row: Row;
  strings: Strings;
  onJump: (rowId: string) => void;
  onHeightChange?: () => void;
}) => {
  const [expanded, setExpanded] = useState(false);
  const [truncated, setTruncated] = useState(false);
  const textRef = useRef<HTMLDivElement>(null);

  useLayoutEffect(() => {
    setExpanded(false);
  }, [row.id]);

  useLayoutEffect(() => {
    const el = textRef.current;
    if (!el || expanded) return;
    setTruncated(el.scrollHeight > el.clientHeight + 1);
  }, [row.id, row.text, expanded]);

  useLayoutEffect(() => {
    onHeightChange?.();
  }, [row.id, expanded, onHeightChange]);

  const trimmedText = row.text.trim();
  const attachmentLabel = row.attachments.length === 1
    ? row.attachments[0].name
    : row.attachments.length > 1
      ? `${row.attachments[0].name} (+${row.attachments.length - 1})`
      : "";
  const jumpLabel = strings.jumpToQuestion || strings.you || "Jump to Question";

  const onBodyClick = () => {
    if (trimmedText && (truncated || expanded)) {
      setExpanded(prev => !prev);
    } else {
      onJump(row.id);
    }
  };

  return <div class="sticky-question-inner">
    <div class={`sticky-question-pill${expanded ? " is-expanded" : ""}`} data-message-id={row.id}>
      <button
        type="button"
        class="sticky-question-body"
        aria-expanded={trimmedText && (truncated || expanded) ? expanded : undefined}
        title={trimmedText || attachmentLabel}
        onClick={onBodyClick}
      >
        {trimmedText && <div class={`sticky-question-text${expanded ? " is-expanded" : ""}`} ref={textRef}>{trimmedText}</div>}
        {attachmentLabel && <span class="sticky-question-attachments">{attachmentLabel}</span>}
      </button>
      <button
        type="button"
        class="sticky-question-jump"
        aria-label={jumpLabel}
        title={jumpLabel}
        onClick={() => onJump(row.id)}
      >↑</button>
    </div>
  </div>;
});
