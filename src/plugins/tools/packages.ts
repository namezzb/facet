import { packageSources, type PackagePlatform } from '../../contracts/packages.js';
import { toolCatalog } from '../../contracts/tools.js';
import type { PluginDefinition } from '../../runtime/contracts.js';

export function packageSourceToolsPlugin(): PluginDefinition {
  return { id: 'builtin.tools-package-sources', title: '安装包源工具', description: '下载、列举与清理内容寻址安装包。', provides: [], requires: [toolCatalog, packageSources],
    load: async () => ({ activate(ctx) { const service = ctx.use(packageSources); ctx.use(toolCatalog).register([
      { name: 'facet_package_fetch', description: '下载公开 HTTPS APK/HAP/IPA；SHA-256 必填，成功后返回可交给 facet_*_manage install 的本地路径。私有源由业务插件提供。', inputSchema: { type: 'object', properties: { url: { type: 'string', minLength: 1, maxLength: 8192 }, sha256: { type: 'string', pattern: '^[a-fA-F0-9]{64}$' }, platform: { enum: ['android', 'harmony', 'ios-usb'] }, maxBytes: { type: 'integer', minimum: 1, maximum: 1073741824 } }, required: ['url', 'sha256', 'platform'], additionalProperties: false }, annotations: { readOnlyHint: false, destructiveHint: false, openWorldHint: true }, run: (input, signal) => service.fetch(input as unknown as { url: string; sha256: string; platform: PackagePlatform; maxBytes?: number }, signal) },
      { name: 'facet_package_list', description: '列出本机内容寻址安装包缓存。', inputSchema: { type: 'object', properties: {}, additionalProperties: false }, annotations: { readOnlyHint: true, destructiveHint: false, openWorldHint: false }, run: () => service.list() },
      { name: 'facet_package_prune', description: '按年龄与总字节清理安装包缓存。', inputSchema: { type: 'object', properties: { maxAgeMs: { type: 'integer', minimum: 0 }, maxBytes: { type: 'integer', minimum: 0 } }, additionalProperties: false }, annotations: { readOnlyHint: false, destructiveHint: true, openWorldHint: false }, run: input => service.prune(input) },
    ], ctx.signal); } }),
  };
}
