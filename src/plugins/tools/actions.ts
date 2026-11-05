import { actions, type ActionRequest } from '../../contracts/actions.js';
import type { Selector } from '../../contracts/query.js';
import { toolCatalog } from '../../contracts/tools.js';
import { sdkConnection } from '../../contracts/sdk.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

export function actionToolsPlugin(): PluginDefinition {
  return { id: 'builtin.tools-actions', title: '动作与等待工具', description: 'CLI/MCP 共用语义动作。', provides: [], requires: [toolCatalog, actions, sdkConnection],
    load: async () => ({ activate(ctx) {
      const service = ctx.use(actions);
      ctx.use(toolCatalog).register([
        { name: 'facet_action', description: '新鲜快照 strict 定位后执行 tap/doubleTap/longPress/swipe/fill/clear/key。requestId 持久去重；fill/clear 复验字段值，其余仅返回输入回执。',
          inputSchema: { type: 'object', properties: { requestId: { type: 'string', pattern: '^[a-zA-Z0-9_-]{1,96}$' }, task: { type: 'object' }, lease: { type: 'object' }, sessionId: { type: 'string' }, selector: { type: 'object' }, action: { type: 'object', required: ['kind'] }, timeoutMs: { type: 'integer', minimum: 1, maximum: 120000 } }, required: ['requestId', 'task', 'lease', 'selector', 'action'], additionalProperties: false },
          annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
          run: (args, signal) => { const { timeoutMs, ...request } = args; return service.perform({ ...request, sessionId: request.sessionId ?? ctx.use(sdkConnection).describe().sessionId } as unknown as ActionRequest, { signal, ...(typeof timeoutMs === 'number' ? { timeoutMs } : {}) }); },
        },
        { name: 'facet_wait', description: '轮询新鲜快照等待 present/absent/focused，可绑定 SDK sessionId；不执行输入。',
          inputSchema: { type: 'object', properties: { selector: { type: 'object' }, condition: { enum: ['present', 'absent', 'focused'] }, sessionId: { type: 'string' }, timeoutMs: { type: 'integer', minimum: 1, maximum: 120000 } }, required: ['selector', 'condition'], additionalProperties: false },
          annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false },
          run: async (args, signal) => { const snapshot = await service.wait(args.selector as Selector, args.condition as 'present' | 'absent' | 'focused', { signal, ...(typeof args.sessionId === 'string' ? { sessionId: args.sessionId } : {}), ...(typeof args.timeoutMs === 'number' ? { timeoutMs: args.timeoutMs } : {}) }); return { snapshotId: snapshot.id, sessionId: snapshot.sessionId, completedAt: snapshot.completedAt }; },
        },
      ], ctx.signal);
    } }),
  };
}
