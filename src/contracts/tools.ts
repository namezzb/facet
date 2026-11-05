import type { ServiceRef } from '../runtime/contracts.js';

export interface ToolSpec {
  name: string;
  description: string;
  inputSchema: { type: 'object'; properties: Record<string, unknown>; required?: string[]; additionalProperties?: boolean };
  annotations: { readOnlyHint: boolean; destructiveHint: boolean; openWorldHint: boolean };
}
export interface ToolDefinition extends ToolSpec {
  run(input: Record<string, unknown>, signal: AbortSignal): Promise<unknown> | unknown;
}
export type ToolResult = { ok: true; callId: string; data: unknown } | { ok: false; callId: string; error: { code: string; message: string; details?: unknown } };
export interface ToolCatalog {
  /** Local plugin registration only; callbacks are not a remote contract. Token owns cleanup. */
  register(definitions: ToolDefinition[], lifetime: AbortSignal): string;
  unregister(token: string): void;
  list(): ToolSpec[];
  invoke(name: string, input?: Record<string, unknown>, options?: { signal?: AbortSignal; timeoutMs?: number }): Promise<ToolResult>;
}
export const toolCatalog: ServiceRef<ToolCatalog> = { name: 'facet.tools' };
