import type { Envelope, Transcript } from "./protocol";

export class TranscriptStore {
  private sequence = 0;
  private listeners = new Set<() => void>();
  model: Transcript = {
    rows: [], agentName: "", strings: {}, hiddenCount: 0, generation: 0, scrollToBottomToken: 0, revision: 0,
    status: { isPendingSend: false, isBusy: false, isWaiting: false, hasPendingPermission: false },
  };

  readonly instanceId: string;
  private readonly applyTheme: (theme: Record<string, string>) => void;

  constructor(instanceId: string, applyTheme: (theme: Record<string, string>) => void) {
    this.instanceId = instanceId;
    this.applyTheme = applyTheme;
  }

  subscribe(listener: () => void): () => void {
    this.listeners.add(listener);
    return () => this.listeners.delete(listener);
  }

  receive(envelope: Envelope): boolean {
    if (envelope.instanceId !== this.instanceId || !Number.isSafeInteger(envelope.seq) ||
      envelope.seq <= this.sequence || !Number.isSafeInteger(envelope.sessionGeneration) ||
      envelope.sessionGeneration < this.model.generation) return false;
    const { type, payload, sessionGeneration } = envelope;
    if (!["init", "themeUpdate", "snapshot", "rowUpsert", "statusUpdate", "scrollToBottom"].includes(type)) return false;
    if ((type === "rowUpsert" || type === "statusUpdate" || type === "scrollToBottom") &&
      sessionGeneration !== this.model.generation) return false;
    this.sequence = envelope.seq;
    if (payload.theme) this.applyTheme(payload.theme);
    if (type === "themeUpdate") return true;
    if (type === "init") {
      this.model = { ...this.model, strings: payload.strings ?? {}, revision: this.model.revision + 1 };
    } else if (type === "scrollToBottom") {
      this.model = {
        ...this.model,
        restoreState: undefined,
        scrollToBottomToken: this.model.scrollToBottomToken + 1,
        revision: this.model.revision + 1,
      };
    } else if (type === "snapshot") {
      this.model = {
        ...this.model, rows: payload.rows ?? [], agentName: payload.agentName ?? "",
        status: payload.status ?? this.model.status, hiddenCount: payload.hiddenCount ?? 0,
        generation: sessionGeneration, restoreState: payload.restoreState, revision: this.model.revision + 1,
      };
    } else {
      const byId = new Map(this.model.rows.map(row => [row.id, row]));
      for (const id of payload.removedRowIds ?? []) byId.delete(id);
      for (const row of payload.rows ?? []) byId.set(row.id, row);
      const rows = payload.order
        ? payload.order.flatMap(id => { const row = byId.get(id); return row ? [row] : []; })
        : [...byId.values()];
      this.model = {
        ...this.model, rows, status: payload.status ?? this.model.status,
        hiddenCount: payload.hiddenCount ?? this.model.hiddenCount,
        restoreState: undefined, revision: this.model.revision + 1,
      };
    }
    for (const listener of this.listeners) listener();
    return true;
  }
}

export const instanceId = window.__mactermAgentInstance ?? crypto.randomUUID();
export const store = new TranscriptStore(instanceId, theme => {
  for (const [name, value] of Object.entries(theme)) {
    if (name.startsWith("--") || name === "color-scheme") document.documentElement.style.setProperty(name, value);
  }
});

export function post(type: string, payload: Record<string, unknown> = {}): void {
  window.webkit?.messageHandlers?.mactermAgent?.postMessage({
    type, instanceId, sessionGeneration: store.model.generation, ...payload,
  });
}

export function installBridge(): void {
  let contextRowId: string | undefined;
  window.__mactermAgent = {
    receive: envelope => store.receive(envelope),
    instanceId,
    copyContextMessage() {
      const row = store.model.rows.find(row => row.id === contextRowId);
      if (row) post("copyText", { text: row.text });
    },
  };
  document.addEventListener("contextmenu", event => {
    contextRowId = (event.target as Element).closest<HTMLElement>("[data-message-id]")?.dataset.messageId;
    post("contextMenu", { hasMessage: Boolean(contextRowId) });
  });
  document.addEventListener("click", event => {
    const target = event.target as Element;
    const fileLink = target.closest<HTMLElement>("[data-file-url]");
    if (fileLink) {
      const fileUrl = fileLink.dataset.fileUrl ?? "";
      event.preventDefault();
      if (/^file:\/\/\//i.test(fileUrl)) post("openUrl", { url: fileUrl });
      return;
    }
    const link = target.closest<HTMLAnchorElement>("a[href]");
    if (!link) return;
    event.preventDefault();
    if (/^https?:\/\//i.test(link.href)) post("openUrl", { url: link.href });
  });
  document.addEventListener("keydown", event => {
    if (event.key !== "Enter" && event.key !== " ") return;
    const fileLink = (event.target as Element).closest<HTMLElement>("[data-file-url]");
    if (!fileLink) return;
    const fileUrl = fileLink.dataset.fileUrl ?? "";
    event.preventDefault();
    if (/^file:\/\/\//i.test(fileUrl)) post("openUrl", { url: fileUrl });
  });
  document.addEventListener("pointerdown", () => post("focusPane"), { passive: true });
  document.addEventListener("dragover", event => event.preventDefault());
  document.addEventListener("drop", event => event.preventDefault());
  post("ready");
}
