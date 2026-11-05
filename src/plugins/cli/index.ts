import { toolCatalog, type ToolResult, type ToolSpec } from '../../contracts/tools.js';
import type { PluginDefinition, ServiceRef } from '../../runtime/contracts.js';

export interface CommandLine {
  /** Local catalogs return synchronously; remote-forwarding clients may return a promise. */
  tools(): ToolSpec[] | Promise<ToolSpec[]>;
  call(name: string, input: Record<string, unknown>, options?: { signal?: AbortSignal; timeoutMs?: number }): Promise<ToolResult>;
}
export const commandLine: ServiceRef<CommandLine> = { name: 'facet.cli' };
export function cliPlugin(): PluginDefinition {
  return {
    id: 'builtin.cli', title: 'CLI', description: '结构化工具调用入口，与 MCP 共享目录和结果。', provides: [commandLine], requires: [toolCatalog],
    load: async () => ({ activate(ctx) {
      const tools = ctx.use(toolCatalog);
      ctx.provide(commandLine, { tools: () => tools.list(), call: (name, input, options) => tools.invoke(name, input, options) });
    } }),
  };
}
