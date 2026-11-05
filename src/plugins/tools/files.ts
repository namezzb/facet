import { deviceFiles, type FilePlatform, type FileLocation, type FileRequest, type FileOperation } from '../../contracts/files.js';
import { FacetError } from '../../contracts/errors.js';
import { toolCatalog, type ToolDefinition } from '../../contracts/tools.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

const MAX_BYTES = 32 * 1024 * 1024;
export function fileToolsPlugin(platform: FilePlatform, enableControl = false): PluginDefinition {
  return { id: `builtin.tools-files-${platform}`, title: `${platform} 文件工具`, description: '显式 scope 与目标的列表/传输工具。', provides: [], requires: [toolCatalog, deviceFiles[platform]],
    load: async () => ({ activate(ctx) {
      const service = ctx.use(deviceFiles[platform]); const prefix = `facet_${platform.replaceAll('-', '_')}_files`;
      const location = { type: 'object', properties: {
        target: { type: 'object', properties: { platform: { const: platform }, serial: { type: 'string', minLength: 1, maxLength: 256 } }, required: ['platform', 'serial'], additionalProperties: false },
        scope: { enum: ['app-data', 'app-private', 'external'] }, path: { type: 'string', maxLength: 4096 }, bundleId: { type: 'string', minLength: 1, maxLength: 255 },
      }, required: ['target', 'scope', 'path'], additionalProperties: false };
      const read = { readOnlyHint: true, destructiveHint: false, openWorldHint: false };
      const tools: ToolDefinition[] = [
        { name: `${prefix}_scopes`, description: '查看当前平台文件 scope、可用操作和大小上限。scope 是逻辑路径与平台权限约束，不是对恶意 App/symlink 的安全沙盒。', inputSchema: { type: 'object', properties: {}, additionalProperties: false }, annotations: read, run: () => service.scopes() },
        { name: `${prefix}_list`, description: '列出明确 scope 内的相对路径；path 为空表示根，最多返回 2000 项。iOS 真机 devicectl 不提供该操作，明确返回 unsupported。', inputSchema: { type: 'object', properties: { location, limit: { type: 'integer', minimum: 1, maximum: 2000 } }, required: ['location'], additionalProperties: false }, annotations: read,
          run: (a, signal) => service.list(a.location as FileLocation, { signal, ...(typeof a.limit === 'number' ? { limit: a.limit } : {}) }) },
      ];
      if (enableControl) tools.push({
        name: `${prefix}_transfer`, description: '在 task/lease 指定的设备上 push/pull/remove。push 覆盖目标，remove 可递归删除子目录但拒绝 scope 根；iOS 不支持 remove。pull 返回 base64。单文件最多 32 MiB；本地源先固定到私有暂存，可校验 SHA-256。acknowledged 仅为命令回执，失败后不自动重试。',
        inputSchema: { type: 'object', properties: { location, task: { type: 'object' }, lease: { type: 'object' }, operation: { oneOf: [
          { type: 'object', properties: { kind: { enum: ['pull', 'remove'] } }, required: ['kind'], additionalProperties: false },
          { type: 'object', properties: { kind: { const: 'push' }, sha256: { type: 'string', pattern: '^[a-fA-F0-9]{64}$' }, source: { oneOf: [
            { type: 'object', properties: { path: { type: 'string', minLength: 1, maxLength: 4096 } }, required: ['path'], additionalProperties: false },
            { type: 'object', properties: { base64: { type: 'string', maxLength: Math.ceil(MAX_BYTES / 3) * 4 } }, required: ['base64'], additionalProperties: false },
          ] } }, required: ['kind', 'source'], additionalProperties: false },
        ] } }, required: ['location', 'task', 'lease', 'operation'], additionalProperties: false },
        annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false },
        async run(a, signal) {
          let operation: FileOperation; const input = a.operation as { kind: 'pull' | 'remove' | 'push'; source?: { path?: string; base64?: string }; sha256?: string };
          if (input.kind !== 'push') operation = { kind: input.kind };
          else {
            let source: Extract<FileOperation, { kind: 'push' }>['source'];
            if (input.source?.path !== undefined) source = { kind: 'local', path: input.source.path };
            else {
              const encoded = input.source?.base64;
              if (typeof encoded !== 'string' || encoded.length > Math.ceil(MAX_BYTES / 3) * 4) throw new FacetError('E_FILE_SIZE', 'Invalid inline source');
              const bytes = Buffer.from(encoded, 'base64');
              if (bytes.byteLength > MAX_BYTES || bytes.toString('base64') !== encoded) throw new FacetError('E_FILE_SOURCE', 'Expected canonical base64 of at most 32 MiB');
              source = { kind: 'bytes', bytes };
            }
            operation = { kind: 'push', source, ...(input.sha256 !== undefined ? { sha256: input.sha256 } : {}) };
          }
          const { bytes, ...result } = await service.transfer({ ...a, operation } as unknown as FileRequest, { signal });
          return { ...result, ...(bytes !== undefined ? { encoding: 'base64', content: Buffer.from(bytes).toString('base64') } : {}) };
        },
      });
      ctx.use(toolCatalog).register(tools, ctx.signal);
    } }),
  };
}
