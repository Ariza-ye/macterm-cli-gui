export interface Attachment {
  id: string;
  name: string;
  kind: "image" | "text";
  size: string;
  url: string;
}

export interface Row {
  id: string;
  kind: "user" | "assistant" | "tool";
  text: string;
  name?: string;
  status?: "running" | "completed" | "failed";
  revision: number;
  attachments: Attachment[];
}

export interface Status {
  isPendingSend: boolean;
  isBusy: boolean;
  isWaiting: boolean;
  hasPendingPermission: boolean;
}

export interface ViewState {
  followsBottom: boolean;
  anchorRowId?: string | null;
  anchorOffsetPx: number;
  expandedToolGroupIds: string[];
}

export interface Envelope {
  type: "init" | "themeUpdate" | "snapshot" | "rowUpsert" | "statusUpdate" | "scrollToBottom";
  instanceId: string;
  sessionGeneration: number;
  seq: number;
  payload: {
    theme?: Record<string, string>;
    strings?: Record<string, string>;
    conversationId?: string;
    agentName?: string;
    rows?: Row[];
    order?: string[];
    removedRowIds?: string[];
    hiddenCount?: number;
    status?: Status;
    restoreState?: ViewState;
  };
}

export interface Transcript {
  rows: Row[];
  agentName: string;
  strings: Record<string, string>;
  status: Status;
  hiddenCount: number;
  generation: number;
  restoreState?: ViewState;
  scrollToBottomToken: number;
  revision: number;
}

export interface HostPort {
  postMessage(message: unknown): void;
}

declare global {
  interface Window {
    __mactermAgentInstance?: string;
    webkit?: { messageHandlers?: { mactermAgent?: HostPort } };
    __mactermAgent: {
      receive(envelope: Envelope): boolean;
      readonly instanceId: string;
      copyContextMessage(): void;
    };
  }
}
