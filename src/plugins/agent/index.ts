import { randomUUID } from 'node:crypto';
import { spawn, type ChildProcess } from 'node:child_process';
import { appendFile, mkdir, readFile, writeFile } from 'node:fs/promises';
import { resolve } from 'node:path';
import { Readable, Writable } from 'node:stream';
import {
  ClientSideConnection, ndJsonStream,
  type Client, type ContentBlock, type CreateTerminalRequest, type ReadTextFileRequest,
  type RequestPermissionRequest, type SessionNotification, type WriteTextFileRequest,
} from '@agentclientprotocol/sdk';
import { agentSessions, workspace, type AgentDescriptor, type AgentPermissionMode, type AgentSessionSummary } from '../../contracts/agent.js';
import { FacetError } from '../../contracts/errors.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

interface Terminal { child: ChildProcess; output: string; truncated: boolean; exit?: { exitCode: number | null; signal: string | null }; waiters: Array<(value: { exitCode?: number | null; signal?: string | null }) => void> }
interface LiveSession { summary: AgentSessionSummary; process: ChildProcess; connection: ClientSideConnection; terminals: Map<string, Terminal>; sequence: number; transcript: string; prompt?: Promise<unknown> }
const safeEnv = ['HOME', 'PATH', 'SHELL', 'TMPDIR', 'LANG', 'LC_ALL', 'TZ', 'HTTP_PROXY', 'HTTPS_PROXY', 'NO_PROXY', 'http_proxy', 'https_proxy', 'no_proxy'];

export function agentPlugin(options: { directory: string; configPath: string }): PluginDefinition {
  return { id: 'builtin.agent-sessions', title: 'ACP Agent 会话', description: '外部 Agent 进程、工作区文件/终端边界与持久转录。', provides: [agentSessions], requires: [workspace],
    load: async () => ({ async activate(ctx) {
      const work = ctx.use(workspace); const status = await work.status(); const root = status.root; const store = resolve(options.directory, 'agent-sessions'); await mkdir(store, { recursive: true });
      const parseAgents = async (): Promise<AgentDescriptor[]> => {
        let value: unknown; try { value = JSON.parse(await readFile(options.configPath, 'utf8')); } catch (error) { if ((error as NodeJS.ErrnoException).code === 'ENOENT') return []; throw error; }
        const rows = (value as { agents?: unknown }).agents; if (!Array.isArray(rows)) throw new FacetError('E_AGENT_CONFIG', 'agents.json must contain agents[]');
        return rows.map(row => {
          const value = row as Partial<AgentDescriptor>;
          if (!value || typeof value.id !== 'string' || !/^[a-z][a-z0-9_-]{0,63}$/.test(value.id) || typeof value.title !== 'string' || typeof value.command !== 'string'
            || (value.args !== undefined && (!Array.isArray(value.args) || value.args.some(arg => typeof arg !== 'string')))
            || (value.envAllowlist !== undefined && (!Array.isArray(value.envAllowlist) || value.envAllowlist.some(key => typeof key !== 'string' || !/^[A-Z_][A-Z0-9_]*$/.test(key))))) throw new FacetError('E_AGENT_CONFIG', 'Invalid agent descriptor');
          return { id: value.id, title: value.title, command: value.command, args: value.args ?? [], envAllowlist: value.envAllowlist ?? [] };
        });
      };
      const live = new Map<string, LiveSession>();
      const snapshot = (value: AgentSessionSummary) => structuredClone(value);
      const event = async (session: LiveSession, type: string, data: unknown) => {
        const row = { sequence: ++session.sequence, at: new Date().toISOString(), type, data }; session.summary.updatedAt = row.at;
        await appendFile(session.transcript, `${JSON.stringify(row)}\n`, { encoding: 'utf8', mode: 0o600 });
      };
      const requireSession = (id: string) => { const session = live.get(id); if (!session) throw new FacetError('E_AGENT_SESSION', 'Agent session is not active'); return session; };
      const stopTerminal = (terminal: Terminal) => { if (terminal.exit) return; const pid = terminal.child.pid; if (pid) { try { process.kill(-pid, 'SIGTERM'); } catch { terminal.child.kill('SIGTERM'); } } };
      const stop = async (session: LiveSession) => {
        for (const terminal of session.terminals.values()) stopTerminal(terminal);
        try { await session.connection.cancel({ sessionId: session.summary.acpSessionId }); } catch { /* process may already be gone */ }
        const pid = session.process.pid; if (pid) { try { process.kill(-pid, 'SIGTERM'); } catch { session.process.kill('SIGTERM'); } }
        session.summary.status = 'stopped'; await event(session, 'session.closed', {}); live.delete(session.summary.id);
      };
      ctx.effect('ACP agents and terminals', () => async () => { await Promise.allSettled([...live.values()].map(stop)); });
      ctx.provide(agentSessions, {
        agents: parseAgents,
        list: async () => [...live.values()].map(session => snapshot(session.summary)).sort((a, b) => b.createdAt.localeCompare(a.createdAt)),
        async start(agentId, mode: AgentPermissionMode = 'workspace-write') {
          if (!['read-only', 'workspace-write', 'full'].includes(mode)) throw new FacetError('E_AGENT_INPUT', 'Invalid permission mode');
          if (live.size >= 4) throw new FacetError('E_AGENT_BUSY', 'At most four Agent sessions may run');
          const descriptor = (await parseAgents()).find(agent => agent.id === agentId); if (!descriptor) throw new FacetError('E_AGENT_NOT_FOUND', 'Agent descriptor not found');
          const id = randomUUID(); const transcript = resolve(store, `${id}.ndjson`); await writeFile(transcript, '', { flag: 'wx', mode: 0o600 });
          const env = Object.fromEntries([...safeEnv, ...descriptor.envAllowlist].flatMap(key => process.env[key] === undefined ? [] : [[key, process.env[key]!]]));
          const child = spawn(descriptor.command, descriptor.args, { cwd: root, env, stdio: ['pipe', 'pipe', 'pipe'], shell: false, detached: true, windowsHide: true });
          if (!child.stdin || !child.stdout) throw new FacetError('E_AGENT_START', 'Agent stdio unavailable');
          const summary: AgentSessionSummary = { id, agentId, acpSessionId: '', status: 'starting', mode, createdAt: new Date().toISOString(), updatedAt: new Date().toISOString() };
          const session = { summary, process: child, connection: undefined as unknown as ClientSideConnection, terminals: new Map<string, Terminal>(), sequence: 0, transcript } satisfies LiveSession;
          const boundedPath = async (path: string, access: 'read' | 'write') => work.resolve(path, access);
          const client: Client = {
            sessionUpdate: (update: SessionNotification) => { void event(session, 'session.update', update); },
            requestPermission: (request: RequestPermissionRequest) => {
              if (mode !== 'full') return { outcome: { outcome: 'cancelled' } };
              const option = request.options.find(value => /allow|approve/i.test(value.name ?? value.optionId)) ?? request.options[0];
              return option ? { outcome: { outcome: 'selected', optionId: option.optionId } } : { outcome: { outcome: 'cancelled' } };
            },
            async readTextFile(request: ReadTextFileRequest) { const value = await work.read(await boundedPath(request.path, 'read'), { ...(request.line ? { line: request.line } : {}), ...(request.limit ? { limit: request.limit } : {}) }); return { content: value.content }; },
            async writeTextFile(request: WriteTextFileRequest) { if (mode === 'read-only') throw new Error('Session is read-only'); await work.write(await boundedPath(request.path, 'write'), request.content); return {}; },
            async createTerminal(request: CreateTerminalRequest) {
              if (mode !== 'full') throw new Error('Terminal requires full mode'); if (session.terminals.size >= 8) throw new Error('Terminal limit reached');
              const cwd = await boundedPath(request.cwd ?? root, 'read'); const env = { ...Object.fromEntries(safeEnv.flatMap(key => process.env[key] === undefined ? [] : [[key, process.env[key]!]])), ...Object.fromEntries((request.env ?? []).map(value => [value.name, value.value])) };
              const child = spawn(request.command, request.args ?? [], { cwd, env, stdio: ['ignore', 'pipe', 'pipe'], shell: false, detached: true, windowsHide: true });
              const terminal: Terminal = { child, output: '', truncated: false, waiters: [] }; const terminalId = randomUUID(); const limit = Math.min(request.outputByteLimit ?? 1024 * 1024, 4 * 1024 * 1024);
              const collect = (chunk: Buffer) => { terminal.output += chunk.toString('utf8'); if (Buffer.byteLength(terminal.output) > limit) { terminal.output = Buffer.from(terminal.output).subarray(-limit).toString('utf8'); terminal.truncated = true; } };
              child.stdout?.on('data', collect); child.stderr?.on('data', collect); child.once('exit', (exitCode, signal) => { terminal.exit = { exitCode, signal }; for (const waiter of terminal.waiters) waiter({ exitCode, signal }); terminal.waiters.length = 0; });
              session.terminals.set(terminalId, terminal); return { terminalId };
            },
            terminalOutput: request => { const terminal = session.terminals.get(request.terminalId); if (!terminal) throw new Error('Terminal not found'); return { output: terminal.output, truncated: terminal.truncated, ...(terminal.exit ? { exitStatus: terminal.exit } : {}) }; },
            waitForTerminalExit: request => { const terminal = session.terminals.get(request.terminalId); if (!terminal) throw new Error('Terminal not found'); if (terminal.exit) return terminal.exit; return new Promise(resolve => terminal.waiters.push(resolve)); },
            killTerminal: request => { const terminal = session.terminals.get(request.terminalId); if (!terminal) throw new Error('Terminal not found'); stopTerminal(terminal); return {}; },
            releaseTerminal: request => { const terminal = session.terminals.get(request.terminalId); if (!terminal) return {}; stopTerminal(terminal); session.terminals.delete(request.terminalId); return {}; },
          };
          const stream = ndJsonStream(Writable.toWeb(child.stdin) as WritableStream<Uint8Array>, Readable.toWeb(child.stdout) as ReadableStream<Uint8Array>);
          session.connection = new ClientSideConnection(() => client, stream); live.set(id, session);
          child.stderr?.on('data', chunk => { void event(session, 'process.stderr', String(chunk).slice(0, 65536)); });
          child.once('exit', (code, signal) => { if (session.summary.status !== 'stopped') { session.summary.status = 'failed'; session.summary.error = `Agent process exited (${code ?? signal ?? 'unknown'})`; void event(session, 'process.exit', { code, signal }); } });
          try {
            await session.connection.initialize({ protocolVersion: 1, clientCapabilities: { fs: { readTextFile: true, writeTextFile: mode !== 'read-only' }, terminal: mode === 'full' }, clientInfo: { name: 'facet', title: 'Facet', version: '0.1.0' } });
            const created = await session.connection.newSession({ cwd: root, mcpServers: [] }); summary.acpSessionId = created.sessionId; summary.status = 'ready'; await event(session, 'session.started', { acpSessionId: created.sessionId }); return snapshot(summary);
          } catch (error) { summary.status = 'failed'; summary.error = error instanceof Error ? error.message : String(error); await event(session, 'session.failed', { error: summary.error }); await stop(session); throw error; }
        },
        async prompt(id, text) {
          const session = requireSession(id); if (session.prompt) throw new FacetError('E_AGENT_BUSY', 'Session already has an active turn'); if (!text.trim() || text.length > 200000) throw new FacetError('E_AGENT_INPUT', 'Prompt must be 1..200000 characters');
          session.summary.status = 'running'; await event(session, 'user.message', { text });
          const blocks: ContentBlock[] = [{ type: 'text', text }];
          session.prompt = session.connection.prompt({ sessionId: session.summary.acpSessionId, prompt: blocks }).then(async result => { session.summary.status = 'ready'; session.summary.stopReason = result.stopReason; await event(session, 'turn.completed', result); }, async error => { session.summary.status = 'failed'; session.summary.error = error instanceof Error ? error.message : String(error); await event(session, 'turn.failed', { error: session.summary.error }); throw error; }).finally(() => { delete session.prompt; });
          await session.prompt; return snapshot(session.summary);
        },
        async cancel(id) { const session = requireSession(id); await session.connection.cancel({ sessionId: session.summary.acpSessionId }); await event(session, 'turn.cancelled', {}); return snapshot(session.summary); },
        async close(id) { const session = requireSession(id); const result = snapshot(session.summary); await stop(session); return { ...result, status: 'stopped', updatedAt: new Date().toISOString() }; },
        async transcript(id, after = 0) {
          if (!Number.isSafeInteger(after) || after < 0) throw new FacetError('E_AGENT_INPUT', 'after must be a non-negative integer'); const session = requireSession(id);
          const rows = (await readFile(session.transcript, 'utf8')).split('\n').filter(Boolean).map(line => JSON.parse(line) as { sequence: number; at: string; type: string; data: unknown }).filter(row => row.sequence > after).slice(0, 1000);
          return { session: snapshot(session.summary), events: rows, next: rows.at(-1)?.sequence ?? after };
        },
      });
    } }),
  };
}
