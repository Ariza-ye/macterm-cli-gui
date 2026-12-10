import { useCallback, useLayoutEffect, useRef, useState } from "preact/hooks";
import { post, store } from "../bridge/hostBridge";
import type { ViewState } from "../bridge/protocol";
import { MessageItem, ProgressFooter, ToolGroup } from "./MessageItem";
import { groupRows, readAnchor, restoreAnchor } from "./transcriptState";

export { groupRows, readAnchor, restoreAnchor };

export function TranscriptApp() {
  const [model, setModel] = useState(store.model);
  const [expanded, setExpanded] = useState<string[]>([]);
  const [following, setFollowing] = useState(true);
  const viewport = useRef<HTMLDivElement>(null);
  const content = useRef<HTMLDivElement>(null);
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
  const applyAnchor = useCallback((state: ViewState) => {
    const view = viewport.current;
    if (!view) return;
    cancelAnimationFrame(restoreFrame.current);
    restoring.current = true;
    restoreAnchor(view, state);
    restoreFrame.current = requestAnimationFrame(() => { restoring.current = false; });
  }, []);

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
    report();
  };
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
  return <main class="transcript" aria-label={model.agentName} aria-live="off">
    <div class="transcript-viewport" ref={viewport} onScroll={onScroll}>
      <div class={`transcript-content${!groups.length && !working ? " is-empty" : ""}`} ref={content}>
        {model.hiddenCount > 0 && <div class="history-control"><span class="history-line"/><button type="button" onClick={loadMore}>↑ {model.strings.loadMore}<span class="history-count">{model.hiddenCount}</span></button><span class="history-line"/></div>}
        {!groups.length && !working && <div class="empty-state"><div class="empty-agent"><span class="agent-mark" aria-hidden="true">✳</span>{model.agentName}</div><h1>{model.strings.emptyTitle}</h1><p>{model.strings.emptyDescription}</p></div>}
        {groups.map((group, index) => group.tool
          ? <ToolGroup key={group.id} rows={group.rows} strings={model.strings} expanded={expanded.includes(group.id)} onToggle={toggle}/>
          : <MessageItem key={group.id} row={group.rows[0]} agentName={model.agentName} strings={model.strings}
            streaming={working && !model.status.isWaiting && !model.status.hasPendingPermission && index === groups.length - 1}/>
        )}
        <ProgressFooter status={model.status} strings={model.strings}/>
      </div>
    </div>
    {!following && groups.length > 0 && <button type="button" class="jump-latest" onClick={latest}>↓ <span>{model.strings.latest}</span></button>}
  </main>;
}
