import { agentSessions, workspace, type AgentPermissionMode } from '../../contracts/agent.js';
import { toolCatalog, type ToolDefinition } from '../../contracts/tools.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

const string = { type: 'string', minLength: 1 };
const tool = (name: string, description: string, properties: Record<string, unknown>, required: string[], run: ToolDefinition['run'], write = false, destructive = false, openWorld = false): ToolDefinition => ({
  name, description, inputSchema: { type: 'object', properties, required, additionalProperties: false }, annotations: { readOnlyHint: !write, destructiveHint: destructive, openWorldHint: openWorld }, run,
});
export function workspaceToolsPlugin(): PluginDefinition {
  return { id: 'builtin.tools-workspace', title: '工作区工具', description: '受根目录约束的文件和 Git 上下文。', provides: [], requires: [toolCatalog, workspace],
    load: async () => ({ activate(ctx) { const service = ctx.use(workspace); ctx.use(toolCatalog).register([
      tool('facet_workspace_status', '读取工作区根、Git HEAD/分支和 dirty 状态。', {}, [], () => service.status()),
      tool('facet_workspace_list', '有界列举工作区文件；跳过 .git/node_modules/.run。', { path: { type: 'string' }, depth: { type: 'integer', minimum: 0, maximum: 8 } }, [], input => service.list(input.path as string | undefined, input.depth as number | undefined)),
      tool('facet_workspace_read', '读取工作区内 <=1 MiB 文本并返回 SHA-256。', { path: string, line: { type: 'integer', minimum: 1 }, limit: { type: 'integer', minimum: 1, maximum: 10000 } }, ['path'], input => service.read(input.path as string, input as { line?: number; limit?: number })),
      tool('facet_workspace_write', '原子写入工作区文本；可用 expectedSha256 做并发保护。', { path: string, content: { type: 'string', maxLength: 1048576 }, expectedSha256: { type: 'string', pattern: '^[0-9a-f]{64}$' } }, ['path', 'content'], input => service.write(input.path as string, input.content as string, { ...(input.expectedSha256 ? { expectedSha256: input.expectedSha256 as string } : {}) }), true, true),
      tool('facet_workspace_diff', '读取工作区 Git diff；不执行提交或外部写入。', { path: { type: 'string' }, staged: { type: 'boolean' } }, [], input => service.diff(input.path as string | undefined, input.staged as boolean | undefined)),
    ], ctx.signal); } }),
  };
}
export function agentToolsPlugin(): PluginDefinition {
  return { id: 'builtin.tools-agents', title: 'Agent 会话工具', description: 'ACP 会话、转录和显式权限模式。', provides: [], requires: [toolCatalog, agentSessions],
    load: async () => ({ activate(ctx) { const service = ctx.use(agentSessions); ctx.use(toolCatalog).register([
      tool('facet_agent_list', '列出 agents.json 中登记的 ACP Agent。', {}, [], () => service.agents()),
      tool('facet_agent_sessions', '列出当前进程拥有的 Agent 会话。', {}, [], () => service.list()),
      tool('facet_agent_start', '启动一个 ACP Agent。read-only 禁写；workspace-write 允许 ACP 文件写但无终端；full 允许终端并批准 Agent 权限请求。', { agentId: string, mode: { enum: ['read-only', 'workspace-write', 'full'] } }, ['agentId'], input => service.start(input.agentId as string, input.mode as AgentPermissionMode | undefined), true, false, true),
      tool('facet_agent_prompt', '向已有 ACP 会话发送一轮文本并等待结束。', { id: string, text: { type: 'string', minLength: 1, maxLength: 200000 } }, ['id', 'text'], input => service.prompt(input.id as string, input.text as string), true, false, true),
      tool('facet_agent_transcript', '读取当前会话有界 NDJSON 转录。', { id: string, after: { type: 'integer', minimum: 0 } }, ['id'], input => service.transcript(input.id as string, input.after as number | undefined)),
      tool('facet_agent_cancel', '取消当前 Agent turn，不自动关闭进程。', { id: string }, ['id'], input => service.cancel(input.id as string), true, true, true),
      tool('facet_agent_close', '关闭 Agent 会话及其进程组/终端。', { id: string }, ['id'], input => service.close(input.id as string), true, true, true),
    ], ctx.signal); } }),
  };
}
