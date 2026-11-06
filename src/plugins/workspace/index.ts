import { createHash, randomUUID } from 'node:crypto';
import { execFile } from 'node:child_process';
import { lstat, mkdir, readFile, readdir, realpath, rename, rm, stat, writeFile } from 'node:fs/promises';
import { basename, dirname, isAbsolute, relative, resolve, sep } from 'node:path';
import { promisify } from 'node:util';
import { workspace } from '../../contracts/agent.js';
import { FacetError } from '../../contracts/errors.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

const execute = promisify(execFile);
const sha = (bytes: string | Buffer) => createHash('sha256').update(bytes).digest('hex');
const ignored = new Set(['.git', 'node_modules', '.facet', '.run']);

export function workspacePlugin(rootPath: string): PluginDefinition {
  return { id: 'builtin.workspace', title: '工作区', description: '有界文件、Git 状态与 diff；所有路径受根目录约束。', provides: [workspace], requires: [],
    load: async () => ({ async activate(ctx) {
      const root = await realpath(rootPath);
      const rootInfo = await stat(root); if (!rootInfo.isDirectory()) throw new FacetError('E_WORKSPACE_ROOT', 'Workspace root is not a directory');
      const inside = (candidate: string) => candidate === root || candidate.startsWith(`${root}${sep}`);
      const normalize = (input: string) => {
        if (input.includes('\0')) throw new FacetError('E_WORKSPACE_PATH', 'NUL is not allowed');
        const candidate = resolve(root, input || '.'); if (!inside(candidate)) throw new FacetError('E_WORKSPACE_PATH', 'Path escapes workspace'); return candidate;
      };
      const resolveBounded = async (input: string, mode: 'read' | 'write') => {
        const candidate = normalize(input);
        if (mode === 'read') { const canonical = await realpath(candidate); if (!inside(canonical)) throw new FacetError('E_WORKSPACE_PATH', 'Symlink escapes workspace'); return canonical; }
        const parent = await realpath(dirname(candidate)); if (!inside(parent)) throw new FacetError('E_WORKSPACE_PATH', 'Write parent escapes workspace');
        const existing = await realpath(candidate).catch(() => null); if (existing && !inside(existing)) throw new FacetError('E_WORKSPACE_PATH', 'Symlink escapes workspace');
        return candidate;
      };
      const git = async (args: string[], max = 4 * 1024 * 1024) => {
        try { const result = await execute('git', ['-C', root, ...args], { maxBuffer: max, timeout: 30000, signal: ctx.signal }); return result.stdout.trimEnd(); }
        catch (error) { if ((error as { code?: number }).code === 128) return null; throw error; }
      };
      ctx.provide(workspace, {
        resolve: resolveBounded,
        async status() {
          const head = await git(['rev-parse', 'HEAD']);
          if (!head) return { root, git: null };
          const [branch, porcelain] = await Promise.all([git(['branch', '--show-current']), git(['status', '--short', '--untracked-files=normal'])]);
          return { root, git: { branch: branch || null, head, porcelain: porcelain ?? '', dirty: Boolean(porcelain) } };
        },
        async list(path = '', depth = 2) {
          if (!Number.isSafeInteger(depth) || depth < 0 || depth > 8) throw new FacetError('E_WORKSPACE_INPUT', 'depth must be 0..8');
          const start = await resolveBounded(path, 'read'); const entries: Array<{ path: string; kind: 'file' | 'directory' | 'symlink'; bytes?: number }> = [];
          const visit = async (directory: string, level: number): Promise<void> => {
            for (const entry of await readdir(directory, { withFileTypes: true })) {
              if (ignored.has(entry.name)) continue;
              if (entries.length >= 2000) throw new FacetError('E_WORKSPACE_BUDGET', 'Directory listing exceeds 2000 entries');
              const absolute = resolve(directory, entry.name); const info = await lstat(absolute); const path = relative(root, absolute).split(sep).join('/');
              const kind = info.isSymbolicLink() ? 'symlink' : info.isDirectory() ? 'directory' : 'file';
              entries.push({ path, kind, ...(kind === 'file' ? { bytes: info.size } : {}) });
              if (kind === 'directory' && level < depth) await visit(absolute, level + 1);
            }
          };
          const startInfo = await stat(start); if (!startInfo.isDirectory()) throw new FacetError('E_WORKSPACE_PATH', 'List target is not a directory'); await visit(start, 0); return entries;
        },
        async read(path, options = {}) {
          const absolute = await resolveBounded(path, 'read'); const info = await stat(absolute); if (!info.isFile() || info.size > 1024 * 1024) throw new FacetError('E_WORKSPACE_BUDGET', 'Readable text file must be <=1 MiB');
          const content = await readFile(absolute, 'utf8'); const lines = content.split(/\r?\n/); const line = options.line ?? 1; const limit = options.limit ?? lines.length;
          if (!Number.isSafeInteger(line) || line < 1 || !Number.isSafeInteger(limit) || limit < 1 || limit > 10000) throw new FacetError('E_WORKSPACE_INPUT', 'line/limit out of range');
          return { path: relative(root, absolute).split(sep).join('/'), content: lines.slice(line - 1, line - 1 + limit).join('\n'), sha256: sha(content), bytes: info.size };
        },
        async write(path, content, options = {}) {
          if (typeof content !== 'string' || Buffer.byteLength(content) > 1024 * 1024) throw new FacetError('E_WORKSPACE_BUDGET', 'Write content must be text <=1 MiB');
          const absolute = await resolveBounded(path, 'write'); const prior = await readFile(absolute).catch(() => null);
          if (options.expectedSha256 !== undefined && (!prior || sha(prior) !== options.expectedSha256)) throw new FacetError('E_WORKSPACE_REVISION', 'File content changed');
          await mkdir(dirname(absolute), { recursive: true }); const temporary = resolve(dirname(absolute), `.${basename(absolute)}.${randomUUID()}.tmp`);
          await writeFile(temporary, content, { flag: 'wx', mode: 0o600 }); try { await rename(temporary, absolute); } finally { await rm(temporary, { force: true }).catch(() => {}); }
          return { path: relative(root, absolute).split(sep).join('/'), sha256: sha(content), bytes: Buffer.byteLength(content) };
        },
        async diff(path, staged = false) {
          const args = ['diff', '--no-ext-diff', '--no-color', ...(staged ? ['--cached'] : []), ...(path ? ['--', path] : [])];
          const output = await git(args, 8 * 1024 * 1024); if (output === null) throw new FacetError('E_WORKSPACE_GIT', 'Workspace is not a Git repository');
          const bytes = Buffer.byteLength(output); return { root, diff: bytes > 4 * 1024 * 1024 ? Buffer.from(output).subarray(0, 4 * 1024 * 1024).toString('utf8') : output, truncated: bytes > 4 * 1024 * 1024 };
        },
      });
    } }),
  };
}
