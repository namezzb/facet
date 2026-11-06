import { createHash, randomUUID } from 'node:crypto';
import { lstat, mkdir, readFile, readdir, realpath, rm, writeFile } from 'node:fs/promises';
import { dirname, join, relative, resolve, sep } from 'node:path';
import { builtinGuides, maintenance } from '../../contracts/operations.js';
import { FacetError } from '../../contracts/errors.js';
import type { PluginDefinition } from '../../runtime/contracts.js';
import { unzipAsync, zipAsync } from '../../shared/zip.js';

const version = '0.1.0'; const sha = (value: string | Uint8Array) => createHash('sha256').update(value).digest('hex');
const guideCatalog = [
  { id: 'facet-overview', title: 'Facet 快速入口', description: '按任务装配插件并判断验证等级。', content: '# Facet 快速入口\n\n先运行 `facet tools` 查看当前 profile 的真实能力。离线证据、设备控制、Agent、远程主机和业务插件分别按需装配。编译、fixture、真实设备与业务 E2E 是不同验证等级。\n' },
  { id: 'device-workflow', title: '设备操作边界', description: '发现、租约、观测、动作和证据的顺序。', content: '# 设备工作流\n\n先发现目标并读取 capability，再创建 task/取得准确 lease。动作前用新快照重新定位，派发后分别记录 acknowledged、verified 或 unknown。设备写入不自动重试，结束时释放 lease。\n' },
  { id: 'plugin-authoring', title: '插件开发', description: '契约、生命周期、审批和宿主资源。', content: '# 插件开发\n\n插件只依赖 Facet 契约，服务必须是扁平方法对象。所有监听器、进程和流登记 disposer。外部插件先登记、审批、启用，再装载；私有存储、secret、fetch、Panel/overlay 都必须在 `facet-plugin.json` 声明权限。业务耦合实现保持外置。\n' },
] as const;

export function operationsPlugin(dataDirectory: string): PluginDefinition {
  return { id: 'builtin.operations', title: '内置指南与维护', description: '内置操作指南、数据备份和重启前恢复暂存。', provides: [builtinGuides, maintenance], requires: [],
    load: async () => ({ async activate(ctx) {
      const root = await realpath(dataDirectory).catch(async () => { await mkdir(dataDirectory, { recursive: true }); return realpath(dataDirectory); });
      const inventory = () => guideCatalog.map(guide => ({ id: guide.id, title: guide.title, description: guide.description, files: [{ path: 'SKILL.md', mediaType: 'text/markdown', bytes: Buffer.byteLength(guide.content), sha256: sha(guide.content) }] }));
      ctx.provide(builtinGuides, {
        list: async () => ({ version, guides: inventory() }),
        read: async (id, path = 'SKILL.md') => { if (!/^[a-z0-9-]+$/.test(id) || path !== 'SKILL.md') throw new FacetError('E_GUIDE_INPUT', 'Guide identifiers must be exact catalog keys'); const guide = guideCatalog.find(value => value.id === id); if (!guide) throw new FacetError('E_GUIDE_NOT_FOUND', 'Guide not found'); return { version, guideId: id, path, content: guide.content, mediaType: 'text/markdown', sha256: sha(guide.content) }; },
      });
      const collect = async () => {
        const files: Record<string, Uint8Array> = {}; let expandedBytes = 0; let count = 0;
        const visit = async (directory: string): Promise<void> => {
          for (const name of await readdir(directory)) {
            if (name === 'locks' || name.startsWith('.restore-')) continue;
            const absolute = join(directory, name); const info = await lstat(absolute); if (info.isSymbolicLink()) throw new FacetError('E_MAINTENANCE_LINK', `Backup refuses symlink: ${relative(root, absolute)}`);
            if (info.isDirectory()) { await visit(absolute); continue; } if (!info.isFile()) continue;
            const path = relative(root, absolute).split(sep).join('/'); if (++count > 10000) throw new FacetError('E_MAINTENANCE_BUDGET', 'Backup exceeds 10000 files'); const bytes = new Uint8Array(await readFile(absolute)); expandedBytes += bytes.length; if (expandedBytes > 64 * 1024 * 1024) throw new FacetError('E_MAINTENANCE_BUDGET', 'Backup exceeds 64 MiB expanded'); files[`data/${path}`] = bytes;
          }
        };
        await visit(root); return { files, count, expandedBytes };
      };
      ctx.provide(maintenance, {
        async backup() {
          const createdAt = new Date().toISOString(); const collected = await collect(); const manifest = new TextEncoder().encode(JSON.stringify({ schema: 'facet.maintenance.v1', version, createdAt, files: collected.count, expandedBytes: collected.expandedBytes }, null, 2));
          const bytes = await zipAsync({ 'manifest.json': manifest, ...collected.files }, { level: 6 }); if (bytes.length > 64 * 1024 * 1024) throw new FacetError('E_MAINTENANCE_BUDGET', 'Compressed backup exceeds 64 MiB'); return { bytes, files: collected.count, expandedBytes: collected.expandedBytes, createdAt };
        },
        async stageRestore(bytes) {
          if (bytes.length > 64 * 1024 * 1024) throw new FacetError('E_MAINTENANCE_BUDGET', 'Backup exceeds 64 MiB'); const entries = await unzipAsync(bytes); const names = Object.keys(entries); if (!names.includes('manifest.json') || names.length > 10001) throw new FacetError('E_MAINTENANCE_ARCHIVE', 'Invalid maintenance archive');
          let manifest: { schema?: string; createdAt?: string }; try { manifest = JSON.parse(new TextDecoder().decode(entries['manifest.json'])) as typeof manifest; } catch { throw new FacetError('E_MAINTENANCE_ARCHIVE', 'Invalid manifest JSON'); } if (manifest.schema !== 'facet.maintenance.v1') throw new FacetError('E_MAINTENANCE_ARCHIVE', 'Unsupported maintenance archive');
          const staging = resolve(dirname(root), `.restore-${randomUUID()}`); await mkdir(staging, { recursive: false, mode: 0o700 }); let count = 0; let expandedBytes = 0;
          try {
            for (const [name, content] of Object.entries(entries)) {
              if (name === 'manifest.json') continue; if (!name.startsWith('data/') || name.includes('\\') || name.split('/').some(part => !part || part === '.' || part === '..')) throw new FacetError('E_MAINTENANCE_ARCHIVE', `Unsafe archive path: ${name}`);
              expandedBytes += content.length; if (expandedBytes > 64 * 1024 * 1024) throw new FacetError('E_MAINTENANCE_BUDGET', 'Expanded restore exceeds 64 MiB'); const target = resolve(staging, name.slice(5)); if (target !== staging && !target.startsWith(`${staging}${sep}`)) throw new FacetError('E_MAINTENANCE_ARCHIVE', 'Restore path escapes staging'); await mkdir(dirname(target), { recursive: true }); await writeFile(target, content, { flag: 'wx', mode: 0o600 }); count++;
            }
            await writeFile(join(staging, 'RESTORE.json'), JSON.stringify({ sourceCreatedAt: manifest.createdAt ?? null, stagedAt: new Date().toISOString(), target: root }, null, 2), { flag: 'wx', mode: 0o600 });
          } catch (error) { await rm(staging, { recursive: true, force: true }); throw error; }
          return { stagingDirectory: staging, files: count, expandedBytes, createdAt: manifest.createdAt ?? 'unknown', requiresRestart: true };
        },
      });
    } }),
  };
}
