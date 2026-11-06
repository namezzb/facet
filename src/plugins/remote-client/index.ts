import { commandLine, type CommandLine } from '../cli/index.js';
import type { ToolSpec, ToolResult } from '../../contracts/tools.js';
import type { PluginDefinition } from '../../runtime/contracts.js';
import { FacetError } from '../../contracts/errors.js';

/**
 * P24 远程工具客户端：把远端 device-host（Inspector HTTP 面的 /api/tools）当作本进程的
 * CLI 工具来源——list/invoke 原样转发，结果与错误语义同本地工具目录。
 * 无认证与所有权协商（后续批次）；URL 不得带凭据。服务端另有请求超时上限。
 */
export function remoteClientPlugin(url: string, token?: string): PluginDefinition {
  const parsed = new URL(url);
  if (parsed.username || parsed.password || (parsed.protocol !== 'http:' && parsed.protocol !== 'https:')) {
    throw new FacetError('E_REMOTE_URL', 'Remote host requires a credential-free http(s) URL');
  }
  return {
    id: 'builtin.remote-client', title: '远程工具客户端', description: '转发远端 device-host 的工具目录与调用；本机无插件。',
    provides: [commandLine], requires: [],
    load: async () => ({ activate(ctx) {
      const request = async (path: string, init: RequestInit, timeoutMs: number): Promise<unknown> => {
        const headers = new Headers(init.headers);
        if (token) headers.set('Authorization', `Bearer ${token}`);
        const response = await fetch(new URL(path, parsed.href), {
          ...init, headers,
          signal: AbortSignal.any([ctx.signal, ...(init.signal ? [init.signal] : []), AbortSignal.timeout(timeoutMs)]),
        });
        const data: unknown = await response.json().catch(() => null);
        if (!response.ok) {
          const message = data && typeof data === 'object' && typeof (data as { error?: unknown }).error === 'string' ? (data as { error: string }).error : `HTTP ${response.status}`;
          throw new FacetError('E_REMOTE_HOST', message);
        }
        return data;
      };
      const list = () => request('/api/tools', { method: 'GET' }, 30000) as Promise<ToolSpec[]>;
      const invoke = (name: string, input: Record<string, unknown> = {}, options: { signal?: AbortSignal; timeoutMs?: number } = {}) => {
        const timeoutMs = options.timeoutMs ?? 30000;
        if (!Number.isSafeInteger(timeoutMs) || timeoutMs < 1 || timeoutMs > 120000) throw new FacetError('E_REMOTE_TIMEOUT', 'timeoutMs must be 1..120000');
        return request(`/api/tools/${encodeURIComponent(name)}`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(input), ...(options.signal ? { signal: options.signal } : {}) }, timeoutMs) as Promise<ToolResult>;
      };
      const tools: CommandLine = { tools: list, call: invoke };
      ctx.provide(commandLine, tools);
    } }),
  };
}
