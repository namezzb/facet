import { authority, type TaskProof, type LeaseGrant } from '../../contracts/authority.js';
import { toolCatalog, type ToolDefinition } from '../../contracts/tools.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

const string = { type: 'string', minLength: 1, maxLength: 1024 };
const ttl = { type: 'integer', minimum: 1, maximum: 300 };
const taskSchema = { type: 'object', properties: { id: string, token: string }, required: ['id', 'token'], additionalProperties: false };
const leaseSchema = { type: 'object', properties: { deviceId: string, owner: string, leaseId: string, fenceEpoch: { type: 'integer', minimum: 1 }, acquiredAt: { type: 'number' }, expiresAt: { type: 'number' }, claimOwner: string }, required: ['deviceId', 'owner', 'leaseId', 'fenceEpoch'], additionalProperties: false };
function tool(name: string, description: string, properties: Record<string, unknown>, required: string[], run: ToolDefinition['run'], write = true): ToolDefinition {
  return { name, description, inputSchema: { type: 'object', properties, required, additionalProperties: false }, annotations: { readOnlyHint: !write, destructiveHint: false, openWorldHint: false }, run };
}
export function authorityToolsPlugin(): PluginDefinition {
  return {
    id: 'builtin.tools-authority', title: '使用权工具', description: '跨 CLI/MCP 进程的任务、租约、排队与观众管理。', provides: [], requires: [toolCatalog, authority],
    load: async () => ({ activate(ctx) {
      const service = ctx.use(authority);
      ctx.use(toolCatalog).register([
        tool('facet_task_create', '创建有 TTL 的任务身份；token 仅本次返回，请作为私密凭据保管。任务独立于 CLI 进程，结束时显式 close。', { label: { type: 'string', minLength: 1, maxLength: 128 }, ttlSeconds: { type: 'integer', minimum: 1, maximum: 3600 } }, ['label'], a => service.createTask(a.label as string, a.ttlSeconds as number | undefined)),
        tool('facet_task_renew', '凭任务 token 续期。不会复活已经过期的任务。', { task: taskSchema, ttlSeconds: { type: 'integer', minimum: 1, maximum: 3600 } }, ['task'], a => service.renewTask(a.task as TaskProof, a.ttlSeconds as number | undefined)),
        tool('facet_task_close', '关闭任务，同时撤销其租约、排队和观众记录。', { task: taskSchema }, ['task'], async a => { await service.closeTask(a.task as TaskProof); return { closed: true }; }),
        tool('facet_claim', '从候选物理目标中原子取得一台的使用权；冲突则 FIFO 排队。本机目录仲裁，不宣称远端 SDK fence。', { task: taskSchema, targets: { type: 'array', items: string, minItems: 1, maxItems: 64, uniqueItems: true }, ttlSeconds: ttl, waitSeconds: ttl }, ['task', 'targets'], a => service.claim(a.task as TaskProof, a.targets as string[], { ...(a.ttlSeconds !== undefined ? { ttlSeconds: a.ttlSeconds as number } : {}), ...(a.waitSeconds !== undefined ? { waitSeconds: a.waitSeconds as number } : {}) })),
        tool('facet_claim_ticket', '查看排队位置，或领取已授予的租约（授予只领取一次）。', { task: taskSchema, ticketId: string }, ['task', 'ticketId'], a => service.ticket(a.task as TaskProof, a.ticketId as string)),
        tool('facet_claim_cancel', '取消任务自己的排队请求，释放尚未领取的授予。', { task: taskSchema, ticketId: string }, ['task', 'ticketId'], async a => { await service.cancel(a.task as TaskProof, a.ticketId as string); return { cancelled: true }; }),
        tool('facet_lease_renew', '携带原 leaseId/fence 续租；旧授予不能续租新所有者。', { task: taskSchema, lease: leaseSchema, ttlSeconds: ttl }, ['task', 'lease'], a => service.renew(a.task as TaskProof, a.lease as LeaseGrant, a.ttlSeconds as number | undefined)),
        tool('facet_release', '只释放当前任务的准确授予，随后提升队列。', { task: taskSchema, lease: leaseSchema }, ['task', 'lease'], async a => { await service.release(a.task as TaskProof, a.lease as LeaseGrant); return { released: true }; }),
        tool('facet_authority_status', '查看持有者、排队数量和观众；不返回秘密 token 或 leaseId。', { target: string }, ['target'], a => service.status(a.target as string), false),
        tool('facet_view', '登记只读观众，不占用写入所有权；重复调用更新 TTL。', { task: taskSchema, target: string, ttlSeconds: ttl }, ['task', 'target'], async a => { await service.view(a.task as TaskProof, a.target as string, a.ttlSeconds as number | undefined); return { observing: true }; }),
        tool('facet_unview', '移除任务在目标上的观众记录。', { task: taskSchema, target: string }, ['task', 'target'], async a => { await service.unview(a.task as TaskProof, a.target as string); return { observing: false }; }),
      ], ctx.signal);
    } }),
  };
}
