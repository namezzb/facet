import type { ServiceRef } from '../runtime/contracts.js';

/**
 * P19 外部 catalog：设计 Token catalog 由独立插件提供，算法与装配不写死业务 catalog。
 * 契约只约定形状：版本列表、按端读取、可选的模式轴与源码引用收窄。
 */
export interface TokenCatalogVersion {
  /** 与那份 catalog 的 `version` 相同；请求用它（或 `label`）选。 */
  version: string;
  /** 给人看的短名；缺省显示 `version`。 */
  label?: string;
  /** 不指定 catalogVersion 时用的那份。 */
  default?: boolean;
}

export interface TokenCatalogInput {
  platform?: string;
  bundleId?: string;
  appVersion?: string;
  buildId?: string;
  /** 请求的那份：认 catalog 的 `version`，也认 provider 给的 `label`。 */
  catalogVersion?: string;
}

export interface TokenCatalogEntry {
  /** 校验通过的 catalog；本端没有或请求版本不存在为 null。 */
  catalog: unknown | null;
  /** 本端可用的全部版本；provider 没列就省略。 */
  versions?: TokenCatalogVersion[];
  /** catalog 结构校验未通过的前几条。 */
  problems?: string[];
}

export interface TokenCatalogAnnotate {
  /** 类名 → 这个类在源码里引用过的 token 名。 */
  references?: Record<string, string[]>;
  /** 调用点事实（写死值证据）；形状在算法侧再校验。 */
  facts?: unknown[];
  /** 事实从哪来（如「构建 …」「源码」）。 */
  factsSource?: string;
  /** 这次的事实还在准备，先给的是兜底那份。 */
  pending?: boolean;
}

export interface TokenCatalog {
  /** 列出本端可用版本。 */
  versions(input: Omit<TokenCatalogInput, 'catalogVersion'>): Promise<TokenCatalogVersion[]>;
  /** 读取一份 catalog；版本或端不可用时 catalog 为 null，并带回可用版本或问题。 */
  load(input: TokenCatalogInput): Promise<TokenCatalogEntry>;
  /** 可选：按快照判定整张快照的设计模式轴。 */
  contextAxes?(input: { snapshotId: string } & TokenCatalogInput): Promise<Record<string, string> | null>;
  /** 可选：快照里类名的源码 token 引用与调用点事实。 */
  annotate?(input: { snapshotId: string; classNames: string[] } & TokenCatalogInput): Promise<TokenCatalogAnnotate | null>;
}

export const tokenCatalog: ServiceRef<TokenCatalog> = { name: 'facet.token-catalog' };
