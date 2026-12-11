import { useCallback, useLayoutEffect, useMemo, useRef, useState } from "preact/hooks";
import { post, store } from "../bridge/hostBridge";
import type { ViewState } from "../bridge/protocol";
import { MessageItem, ProgressFooter, StickyQuestionBar, ToolGroup } from "./MessageItem";
import {
  computeStickyQuestion,
  groupRows,
  readAnchor,
  restoreAnchor,
  STICKY_DEFAULT_BAR_HEIGHT_PX,
} from "./transcriptState";

export { computeStickyQuestion, groupRows, readAnchor, restoreAnchor };

export function TranscriptApp() {
  const [model, setModel] = useState(store.model);
  const [expanded, setExpanded] = useState<string[]>([]);
  const [following, setFollowing] = useState(true);
  const [stickyRowId, setStickyRowId] = useState<string | null>(null);
  const viewport = useRef<HTMLDivElement>(null);
  const content = useRef<HTMLDivElement>(null);
  const stickyBar = useRef<HTMLDivElement>(null);
  const stickyOffset = useRef(0);
  const reading = useRef<ViewState>({ followsBottom: true, anchorOffsetPx: 0, expandedToolGroupIds: [] });
  const expandedRef = useRef(expanded);
  const pendingState = useRef<ViewState | undefined>(undefined);
  const stateTimer = useRef<ReturnType<typeof setTimeout> | undefined>(undefined);
  const restoring = useRef(false);
  const restoreFrame = useRef(0);
  const lastScrollToken = useRef(store.model.scrollToBottomToken);

  const capture = useCallback(() => viewport.current
    ? readAnchor(viewport.current, expandedRef.current, reading.current.followsBottom) : reading.current, []);
  const report = useCallback(() => {
    clearTimeout(stateTimer.current);
    stateTimer.current = setTimeout(() => post("viewState", { state: reading.current }), 200);
  }, []);
  const applyStickyOffset = useCallback((offsetY: number) => {
    stickyOffset.current = offsetY;
    const bar = stickyBar.current;
    if (!bar) return;
    bar.style.transform = offsetY < -0.5 ? `translate3d(0, ${offsetY}px, 0)` : "";
  }, []);
  const syncStickyQuestion = useCallback(() => {
    const view = viewport.current;
    if (!view) return;
    const elements = view.querySelectorAll<HTMLElement>("[data-sticky-question-id]");
    const barHeight = stickyBar.current?.offsetHeight || STICKY_DEFAULT_BAR_HEIGHT_PX;
    const next = computeStickyQuestion(view.getBoundingClientRect().top, elements, barHeight);
    applyStickyOffset(next.offsetY);
    setStickyRowId(prev => (prev === next.rowId ? prev : next.rowId));
  }, [applyStickyOffset]);
  const applyAnchor = useCallback((state: ViewState) => {
    const view = viewport.current;
    if (!view) return;
    cancelAnimationFrame(restoreFrame.current);
    restoring.current = true;
    restoreAnchor(view, state);
    syncStickyQuestion();
    restoreFrame.current = requestAnimationFrame(() => {
      restoring.current = false;
      syncStickyQuestion();
    });
  }, [syncStickyQuestion]);

  useLayoutEffect(() => {
    const unsubscribe = store.subscribe(() => {
      const next = store.model;
      if (next.scrollToBottomToken !== lastScrollToken.current) {
        lastScrollToken.current = next.scrollToBottomToken;
        pendingState.current = { ...capture(), followsBottom: true };
      } else {
        pendingState.current = next.restoreState ?? capture();
      }
      if (next.restoreState) {
        expandedRef.current = next.restoreState.expandedToolGroupIds;
        setExpanded(expandedRef.current);
      }
      setModel(next);
    });
    return () => {
      unsubscribe();
      clearTimeout(stateTimer.current);
      cancelAnimationFrame(restoreFrame.current);
    };
  }, [capture]);

  useLayoutEffect(() => {
    if (!viewport.current) return;
    const state = pendingState.current ?? reading.current;
    pendingState.current = undefined;
    applyAnchor(state);
    reading.current = state;
    setFollowing(state.followsBottom);
  }, [model.revision, applyAnchor]);

  useLayoutEffect(() => {
    if (!stickyRowId) return;
    applyStickyOffset(stickyOffset.current);
    syncStickyQuestion();
  }, [stickyRowId, applyStickyOffset, syncStickyQuestion]);

  useLayoutEffect(() => {
    let frame = 0;
    const observer = new ResizeObserver(() => {
      cancelAnimationFrame(frame);
      frame = requestAnimationFrame(() => {
        applyAnchor(reading.current);
      });
    });
    if (content.current) observer.observe(content.current);
    if (viewport.current) observer.observe(viewport.current);
    const selection = () => {
      if (document.getSelection()?.isCollapsed !== false) return;
      reading.current = { ...capture(), followsBottom: false };
      setFollowing(false);
      report();
    };
    document.addEventListener("selectionchange", selection);
    return () => { observer.disconnect(); cancelAnimationFrame(frame); document.removeEventListener("selectionchange", selection); };
  }, [applyAnchor, capture, report]);

  const onScroll = () => {
    const view = viewport.current;
    if (!view || restoring.current) return;
    const followsBottom = view.scrollHeight - view.scrollTop - view.clientHeight < 40;
    reading.current = readAnchor(view, expandedRef.current, followsBottom);
    setFollowing(followsBottom);
    syncStickyQuestion();
    report();
  };
  const jumpToQuestion = useCallback((rowId: string) => {
    const view = viewport.current;
    if (!view) return;
    const target = [...view.querySelectorAll<HTMLElement>("[data-sticky-question-id]")]
      .find(element => element.dataset.stickyQuestionId === rowId);
    if (!target) return;
    const targetTop = Math.max(0, view.scrollTop + target.getBoundingClientRect().top - view.getBoundingClientRect().top - 16);
    reading.current = { ...reading.current, followsBottom: false };
    setFollowing(false);
    view.scrollTo({ top: targetTop, behavior: "smooth" });
    report();
  }, [report]);
  const onUserToggle = useCallback((isExpanded: boolean) => {
    if (!isExpanded) return;
    const captured = capture();
    reading.current = { ...captured, followsBottom: false };
    setFollowing(false);
    report();
  }, [capture, report]);
  const toggle = useCallback((id: string, open: boolean) => {
    const captured = capture();
    const ids = new Set(expandedRef.current);
    if (open) ids.add(id); else ids.delete(id);
    expandedRef.current = [...ids];
    const nextFollowsBottom = open ? false : captured.followsBottom;
    reading.current = { ...captured, followsBottom: nextFollowsBottom, expandedToolGroupIds: expandedRef.current };
    setFollowing(nextFollowsBottom);
    setExpanded(expandedRef.current);
    report();
  }, [capture, report]);
  const loadMore = () => {
    reading.current = { ...capture(), followsBottom: false };
    setFollowing(false);
    post("loadMore", { state: reading.current });
  };
  const latest = () => {
    reading.current = { ...reading.current, followsBottom: true };
    applyAnchor(reading.current);
    setFollowing(true);
    report();
  };
  const working = model.status.isBusy || model.status.isPendingSend;
  const groups = groupRows(model.rows);
  const stickyRow = useMemo(
    () => (stickyRowId ? model.rows.find(row => row.kind === "user" && row.id === stickyRowId) ?? null : null),
    [model.rows, stickyRowId],
  );
  return <main class="transcript" aria-label={model.agentName} aria-live="off">
    <div class="transcript-viewport" ref={viewport} onScroll={onScroll}>
      <div class="sticky-question-anchor" aria-hidden={!stickyRow}>
        {stickyRow && (
          <div class="sticky-question-bar" ref={stickyBar}>
            <StickyQuestionBar
              row={stickyRow}
              strings={model.strings}
              onJump={jumpToQuestion}
              onHeightChange={syncStickyQuestion}
            />
          </div>
        )}
      </div>
      <div class={`transcript-content${!groups.length && !working ? " is-empty" : ""}`} ref={content}>
        {model.hiddenCount > 0 && <div class="history-control"><span class="history-line"/><button type="button" onClick={loadMore}>↑ {model.strings.loadMore}<span class="history-count">{model.hiddenCount}</span></button><span class="history-line"/></div>}
        {!groups.length && !working && <div class="empty-state"><div class="empty-agent"><span class="agent-mark" aria-hidden="true">✳</span>{model.agentName}</div><h1>{model.strings.emptyTitle}</h1><p>{model.strings.emptyDescription}</p></div>}
        {groups.map((group, index) => group.tool
          ? <ToolGroup key={group.id} rows={group.rows} strings={model.strings} expanded={expanded.includes(group.id)} onToggle={toggle}/>
          : <MessageItem key={group.id} row={group.rows[0]} agentName={model.agentName} strings={model.strings}
            streaming={working && !model.status.isWaiting && !model.status.hasPendingPermission && index === groups.length - 1}
            onUserToggle={onUserToggle}/>
        )}
        <ProgressFooter status={model.status} strings={model.strings}/>
      </div>
    </div>
    {!following && groups.length > 0 && <button type="button" class="jump-latest" onClick={latest}>↓ <span>{model.strings.latest}</span></button>}
  </main>;
}
