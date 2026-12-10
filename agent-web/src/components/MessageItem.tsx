import { memo } from "preact/compat";
import type { Row, Status } from "../bridge/protocol";
import { post } from "../bridge/hostBridge";
import { CopyIcon, Markdown } from "../markdown/renderer";

type Strings = Record<string, string>;

export const MessageItem = memo(({ row, agentName, strings, streaming }: {
  row: Row; agentName: string; strings: Strings; streaming: boolean;
}) => <article class={`message message-${row.kind}`} data-row-id={row.id} data-message-id={row.id}>
  {row.kind === "assistant" && <div class="message-author"><span class="agent-mark" aria-hidden="true">✳</span><span>{agentName}</span></div>}
  <div class="message-content">
    {row.text && (row.kind === "user"
      ? <div class="user-text">{row.text}</div>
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
