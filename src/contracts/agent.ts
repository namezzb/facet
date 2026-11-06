import type { ServiceRef } from '../runtime/contracts.js';

export interface WorkspaceEntry { path: string; kind: 'file' | 'directory' | 'symlink'; bytes?: number }
export interface WorkspaceStatus {
  root: string;
  git: null | { branch: string | null; head: string; porcelain: string; dirty: boolean };
}
export interface WorkspaceService {
  status(): Promise<WorkspaceStatus>;
  list(path?: string, depth?: number): Promise<WorkspaceEntry[]>;
  read(path: string, options?: { line?: number; limit?: number }): Promise<{ path: string; content: string; sha256: string; bytes: number }>;
  write(path: string, content: string, options?: { expectedSha256?: string }): Promise<{ path: string; sha256: string; bytes: number }>;
  diff(path?: string, staged?: boolean): Promise<{ root: string; diff: string; truncated: boolean }>;
  resolve(path: string, mode: 'read' | 'write'): Promise<string>;
}
export const workspace: ServiceRef<WorkspaceService> = { name: 'facet.workspace' };

export interface AgentDescriptor { id: string; title: string; command: string; args: string[]; envAllowlist: string[] }
export type AgentPermissionMode = 'read-only' | 'workspace-write' | 'full';
export interface AgentSessionSummary {
  id: string;
  agentId: string;
  acpSessionId: string;
  status: 'starting' | 'ready' | 'running' | 'stopped' | 'failed';
  mode: AgentPermissionMode;
  createdAt: string;
  updatedAt: string;
  stopReason?: string;
  error?: string;
}
export interface AgentSessions {
  agents(): Promise<AgentDescriptor[]>;
  list(): Promise<AgentSessionSummary[]>;
  start(agentId: string, mode?: AgentPermissionMode): Promise<AgentSessionSummary>;
  prompt(id: string, text: string): Promise<AgentSessionSummary>;
  cancel(id: string): Promise<AgentSessionSummary>;
  close(id: string): Promise<AgentSessionSummary>;
  transcript(id: string, after?: number): Promise<{ session: AgentSessionSummary; events: Array<{ sequence: number; at: string; type: string; data: unknown }>; next: number }>;
}
export const agentSessions: ServiceRef<AgentSessions> = { name: 'facet.agent-sessions' };
