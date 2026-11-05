import { sdkInput, type InputRequest } from '../../contracts/input.js';
import { toolCatalog } from '../../contracts/tools.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

export function inputToolsPlugin(): PluginDefinition {
  return {
    id: 'builtin.tools-input', title: '受控输入工具', description: '租约、原生身份 guard 和结果未知语义。', provides: [], requires: [toolCatalog, sdkInput],
    load: async () => ({ activate(ctx) {
      const input = ctx.use(sdkInput);
      ctx.use(toolCatalog).register([{
        name: 'facet_input', description: '发送一次原生输入；须携带任务、当前租约、SDK sessionId 和目标 native runtimeId。acknowledged 仅表示 SDK 回执；unknown 不可自动重试。',
        inputSchema: { type: 'object', properties: {
          task: { type: 'object', required: ['id', 'token'], properties: { id: { type: 'string' }, token: { type: 'string' } }, additionalProperties: false },
          lease: { type: 'object', required: ['deviceId', 'owner', 'leaseId', 'fenceEpoch'], properties: { deviceId: { type: 'string' }, owner: { type: 'string' }, leaseId: { type: 'string' }, fenceEpoch: { type: 'integer', minimum: 1 }, acquiredAt: { type: 'number' }, expiresAt: { type: 'number' }, claimOwner: { type: 'string' } }, additionalProperties: false },
          sessionId: { type: 'string', minLength: 1 }, expectedRuntimeId: { type: 'string' }, command: { type: 'object', required: ['kind'], properties: { kind: { enum: ['tap', 'doubleTap', 'longPress', 'swipe', 'text', 'key', 'dismissKeyboard'] } } },
        }, required: ['task', 'lease', 'sessionId', 'command'], additionalProperties: false },
        annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
        run: (args, signal) => input.send(args as unknown as InputRequest, { signal }),
      }], ctx.signal);
    } }),
  };
}
