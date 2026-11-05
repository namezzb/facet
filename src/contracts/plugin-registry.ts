import type { ServiceRef } from '../runtime/contracts.js';

/**
 * P23 外部插件分发起步：登记本地插件目录并维护审批/启用/回滚状态。
 * 只登记不装载：外部代码的加载、懒激活与运行隔离属后续批次；本契约不执行任何外部内容。
 */
export interface PluginRegistryEntry {
  /** external.<name>；与内置 builtin.* 前缀区分。 */
  id: string;
  version: string;
  /** 登记的本地目录（规范化绝对路径）。 */
  source: { kind: 'local-directory'; path: string };
  installedAt: string;
  updatedAt: string;
  /** 审批门：未审批的插件不能启用。 */
  approved: boolean;
  approvedAt?: string;
  approveNote?: string;
  enabled: boolean;
  /** 登记历史（版本变更留痕），rollback 回到上一登记版本。 */
  history: Array<{ version: string; path: string; at: string; note?: string }>;
}

export interface PluginRegistry {
  list(): Promise<PluginRegistryEntry[]>;
  get(id: string): Promise<PluginRegistryEntry | null>;
  /** 登记一个本地插件目录为当前版本；同 id 不同版本视为升级，旧版本入 history。 */
  register(input: { id: string; version: string; path: string; note?: string }): Promise<PluginRegistryEntry>;
  approve(id: string, note?: string): Promise<PluginRegistryEntry>;
  /** 启用/停用；启用要求已审批。 */
  setEnabled(id: string, enabled: boolean): Promise<PluginRegistryEntry>;
  /** 回滚到上一登记版本；无历史明确拒绝。 */
  rollback(id: string): Promise<PluginRegistryEntry>;
  remove(id: string): Promise<void>;
}

export const pluginRegistry: ServiceRef<PluginRegistry> = { name: 'facet.plugin-registry' };

/**
 * 受信装载器：把登记目录里已审批且已启用的外部插件装载进当前运行时。
 * 外部代码与本仓内置插件同级信任（同进程、无 OS 沙箱）；装载即执行其 load/activate。
 */
export interface ExternalPlugins {
  /** 读取登记目录下 facet-plugin.js 的 default 导出（PluginDefinition 形状），校验后挂载。 */
  load(id: string): Promise<{ id: string; provides: string[]; requires: string[] }>;
}
export const externalPlugins: ServiceRef<ExternalPlugins> = { name: 'facet.external-plugins' };
