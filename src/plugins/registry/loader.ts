import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { externalPlugins, pluginRegistry } from '../../contracts/plugin-registry.js';
import { runtimeControl, type PluginDefinition, type ServiceRef } from '../../runtime/contracts.js';
import { FacetError } from '../../contracts/errors.js';

/**
 * P23 受信装载器：读取登记目录下 facet-plugin.js 的 default 导出，校验 PluginDefinition
 * 形状与登记审批状态后经 runtimeControl.mount 挂载。外部代码与内置插件同级信任（同进程、
 * 无 OS 沙箱）；未审批/未启用的登记明确拒绝。从登记移除不卸载已装载实例。
 */
export function externalPluginsPlugin(): PluginDefinition {
  return {
    id: 'builtin.external-plugins', title: '外部插件装载', description: '把已审批启用的登记装载为运行插件；受信本地代码。',
    provides: [externalPlugins], requires: [pluginRegistry, runtimeControl],
    load: async () => ({ activate(ctx) {
      const registry = ctx.use(pluginRegistry); const control = ctx.use(runtimeControl);
      const isRef = (value: unknown): value is ServiceRef => {
        if (!value || typeof value !== 'object') return false;
        const ref = value as { name?: unknown };
        return typeof ref.name === 'string' && /^facet\.[a-z0-9.-]+$/.test(ref.name);
      };
      ctx.provide(externalPlugins, {
        async load(id) {
          if (typeof id !== 'string' || !/^external\.[a-z][a-z0-9-]{0,63}$/.test(id)) throw new FacetError('E_PLUGIN_ID', 'Invalid external plugin id');
          const entry = await registry.get(id);
          if (!entry) throw new FacetError('E_PLUGIN_NOT_FOUND', `Plugin not registered: ${id}`);
          if (!entry.approved) throw new FacetError('E_PLUGIN_NOT_APPROVED', 'Approve the plugin before loading it');
          if (!entry.enabled) throw new FacetError('E_PLUGIN_DISABLED', 'Enable the plugin before loading it');
          const moduleUrl = pathToFileURL(join(entry.source.path, 'facet-plugin.js')).href;
          const module = await import(moduleUrl).catch(error => {
            throw new FacetError('E_EXTERNAL_MODULE', `facet-plugin.js failed to import: ${error instanceof Error ? error.message : String(error)}`);
          });
          const candidate = (module as { default?: unknown }).default;
          if (!candidate || typeof candidate !== 'object') throw new FacetError('E_EXTERNAL_MODULE', 'facet-plugin.js must default-export a plugin definition');
          const definition = candidate as Partial<PluginDefinition> & { id?: unknown; title?: unknown; description?: unknown; provides?: unknown; requires?: unknown; load?: unknown };
          if (typeof definition.id !== 'string' || definition.id !== entry.id) throw new FacetError('E_EXTERNAL_MODULE', `Definition id must match the registry id: ${entry.id}`);
          if (typeof definition.title !== 'string' || !definition.title || typeof definition.description !== 'string') throw new FacetError('E_EXTERNAL_MODULE', 'Definition needs a title and a description');
          if (!Array.isArray(definition.provides) || !definition.provides.every(isRef) || !Array.isArray(definition.requires) || !definition.requires.every(isRef) || typeof definition.load !== 'function') {
            throw new FacetError('E_EXTERNAL_MODULE', 'Definition needs provides/requires service refs and a load function');
          }
          await control.mount(definition as PluginDefinition);
          return { id: definition.id, provides: definition.provides.map(ref => ref.name), requires: definition.requires.map(ref => ref.name) };
        },
      });
    } }),
  };
}
