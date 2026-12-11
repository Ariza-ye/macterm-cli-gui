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

export interface StickyQuestionElement {
  dataset: { stickyQuestionId?: string };
  getBoundingClientRect(): { top: number; bottom: number; height?: number };
}

export interface StickyQuestionState {
  rowId: string | null;
  offsetY: number;
}

export const STICKY_TOP_INSET_PX = 8;
export const STICKY_TALL_THRESHOLD_PX = 96;
export const STICKY_DEFAULT_BAR_HEIGHT_PX = 56;

export function computeStickyQuestion(
  viewportTop: number,
  elements: Iterable<StickyQuestionElement>,
  barHeight = STICKY_DEFAULT_BAR_HEIGHT_PX,
  topInset = STICKY_TOP_INSET_PX,
  tallThreshold = STICKY_TALL_THRESHOLD_PX,
): StickyQuestionState {
  const list = [...elements];
  if (list.length === 0) return { rowId: null, offsetY: 0 };

  const effectiveBarHeight = Math.max(1, barHeight);
  let activeIndex = -1;

  for (let index = 0; index < list.length; index += 1) {
    const rect = list[index].getBoundingClientRect();
    const relTop = rect.top - viewportTop;
    const relBottom = rect.bottom - viewportTop;
    const height = rect.height ?? (rect.bottom - rect.top);
    const passed = height > tallThreshold ? relBottom <= effectiveBarHeight : relTop <= topInset;
    if (passed) {
      activeIndex = index;
    } else {
      break;
    }
  }

  if (activeIndex < 0) return { rowId: null, offsetY: 0 };

  const activeId = list[activeIndex].dataset.stickyQuestionId ?? null;
  if (!activeId) return { rowId: null, offsetY: 0 };

  const next = list[activeIndex + 1];
  if (next) {
    const nextRelTop = next.getBoundingClientRect().top - viewportTop;
    if (nextRelTop <= topInset) {
      return { rowId: null, offsetY: 0 };
    }
    const pushBoundary = effectiveBarHeight + topInset;
    if (nextRelTop < pushBoundary) {
      return { rowId: activeId, offsetY: nextRelTop - pushBoundary };
    }
  }

  return { rowId: activeId, offsetY: 0 };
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
