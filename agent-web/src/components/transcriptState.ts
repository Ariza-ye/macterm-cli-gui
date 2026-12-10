import type { Row, ViewState } from "../bridge/protocol";

export interface AnchorRowElement {
  dataset: { rowId?: string };
  getBoundingClientRect(): { top: number; bottom: number };
}

export interface AnchorViewport {
  scrollTop: number;
  readonly scrollHeight: number;
  getBoundingClientRect(): { top: number };
  querySelectorAll(selector: string): Iterable<AnchorRowElement>;
}

export function readAnchor(viewport: AnchorViewport, expanded: string[], followsBottom: boolean): ViewState {
  const top = viewport.getBoundingClientRect().top;
  const row = [...viewport.querySelectorAll("[data-row-id]")]
    .find(element => element.getBoundingClientRect().bottom > top + 1);
  return {
    followsBottom,
    expandedToolGroupIds: expanded,
    anchorRowId: row?.dataset.rowId ?? null,
    anchorOffsetPx: row ? row.getBoundingClientRect().top - top : 0,
  };
}

export function restoreAnchor(viewport: AnchorViewport, state: ViewState): void {
  if (state.followsBottom) {
    viewport.scrollTop = viewport.scrollHeight;
    return;
  }
  const row = [...viewport.querySelectorAll("[data-row-id]")]
    .find(element => element.dataset.rowId === state.anchorRowId);
  if (row) viewport.scrollTop += row.getBoundingClientRect().top - viewport.getBoundingClientRect().top - state.anchorOffsetPx;
}

export function groupRows(rows: Row[]): { id: string; rows: Row[]; tool: boolean }[] {
  const groups: { id: string; rows: Row[]; tool: boolean }[] = [];
  for (const row of rows) {
    const last = groups[groups.length - 1];
    if (row.kind === "tool" && last?.tool) last.rows.push(row);
    else groups.push({ id: row.id, rows: [row], tool: row.kind === "tool" });
  }
  return groups;
}
