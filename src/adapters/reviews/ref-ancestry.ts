// Migrated from protocol at cf21b70aca77c2fc8b5d1a461fbe3c9cce4e26e4.
// 331 §3.4 —— 扁平投影上的树关系：沿 `parentRef` 判祖先，不再解析 stablePath 字符串。
//
// `parentRef` 指**最近一个被收录进投影的树上祖先**（投影不收折叠 wrapper、隐藏节点、零面积子树、
// 合成根，直接父节点常常不在里面）。沿这条链走，得到的正好是全部被收录的树上祖先 —— 祖先关系可传递，
// 中间跳过的未收录节点不影响判定。
//
// 与此前的字符串前缀判定相比有两处不同：
// - **复杂度**：此前「对每个节点扫全表做前缀比较」的几处是 O(n²)；这里一次建表，判祖先 O(depth)、
//   取子树 O(子树大小)。
// - **嫁接接缝（D1）**：混合树里嫁接进来的 device 节点保留自己的 `/__device_semantic_overlay__/…` 路径，
//   前缀对不上宿主；树上它就挂在宿主下面。这里按树判，宿主是它们的祖先 —— 兑现了 descendant
//   「支持 grafted 接缝」的约定（automation.ts 的 SelectorExpr 注释）。

export interface RefLinkedNode {
  ref?: string;
  parentRef?: string;
}

export class RefAncestry<T extends RefLinkedNode> {
  private readonly byRef = new Map<string, T>();
  private childrenByRef: Map<string, T[]> | null = null;

  constructor(private readonly nodes: readonly T[]) {
    for (const node of nodes) if (node.ref !== undefined) this.byRef.set(node.ref, node);
  }

  /** 投影里有没有任何父指针 —— 没有就说明 provider 没给树关系。 */
  hasTreeRelations(): boolean {
    return this.nodes.some((node) => node.parentRef !== undefined);
  }

  parentOf(node: T): T | undefined {
    return node.parentRef === undefined ? undefined : this.byRef.get(node.parentRef);
  }

  /** 由近及远的全部祖先。 */
  ancestorsOf(node: T): T[] {
    const out: T[] = [];
    const seen = new Set<T>();
    for (let current = this.parentOf(node); current && !seen.has(current); current = this.parentOf(current)) {
      seen.add(current);
      out.push(current);
    }
    return out;
  }

  /** `ancestor` 是否是 `node` 的（严格）祖先。 */
  isAncestor(ancestor: T, node: T): boolean {
    if (ancestor === node) return false;
    const seen = new Set<T>();
    for (let current = this.parentOf(node); current && !seen.has(current); current = this.parentOf(current)) {
      if (current === ancestor) return true;
      seen.add(current);
    }
    return false;
  }

  /** `node` 有没有祖先落在 `candidates` 里。 */
  hasAncestorIn(node: T, candidates: ReadonlySet<T>): boolean {
    const seen = new Set<T>();
    for (let current = this.parentOf(node); current && !seen.has(current); current = this.parentOf(current)) {
      if (candidates.has(current)) return true;
      seen.add(current);
    }
    return false;
  }

  /** `node` 的全部后代（不含自身），按投影顺序。 */
  descendantsOf(node: T): T[] {
    const children = this.childrenIndex();
    const out: T[] = [];
    const stack = [...(node.ref !== undefined ? children.get(node.ref) ?? [] : [])].reverse();
    const seen = new Set<T>();
    while (stack.length > 0) {
      const current = stack.pop()!;
      if (seen.has(current)) continue;
      seen.add(current);
      out.push(current);
      const next = current.ref !== undefined ? children.get(current.ref) : undefined;
      if (next) for (let i = next.length - 1; i >= 0; i--) stack.push(next[i]!);
    }
    return out;
  }

  private childrenIndex(): Map<string, T[]> {
    if (this.childrenByRef) return this.childrenByRef;
    const index = new Map<string, T[]>();
    for (const node of this.nodes) {
      if (node.parentRef === undefined) continue;
      const list = index.get(node.parentRef);
      if (list) list.push(node);
      else index.set(node.parentRef, [node]);
    }
    this.childrenByRef = index;
    return index;
  }
}

const cache = new WeakMap<readonly RefLinkedNode[], RefAncestry<RefLinkedNode>>();

/**
 * 同一个节点数组只建一次索引。可见性判定等会对同一批节点逐个调用，
 * 每次重建索引就又退回 O(n²)。
 */
export function refAncestryOf<T extends RefLinkedNode>(nodes: readonly T[]): RefAncestry<T> {
  let hit = cache.get(nodes) as RefAncestry<T> | undefined;
  if (!hit) {
    hit = new RefAncestry(nodes);
    cache.set(nodes, hit as unknown as RefAncestry<RefLinkedNode>);
  }
  return hit;
}

// ─────────── 331 §3.4 / D4 —— 投影上的完整 stablePath 按需下发 ───────────
//
// 线上投影默认只带 `parentRef` + `pathSegment`（`?paths=1` 才带完整 stablePath）。需要字符串的客户端
// 在拿到投影的那一处调一次 materializeStablePaths；server 进程内的投影始终带完整路径，不经这里。

export interface PathLinkedNode extends RefLinkedNode {
  stablePath?: string;
  pathSegment?: string;
}

/**
 * 出口侧：去掉**能由 parentRef + pathSegment 还原**的 stablePath。
 * pathSegment 缺省的条目（空串、非斜杠路径这类编不出段的）保留 stablePath —— 否则就丢了。
 * 返回新数组 / 新对象，不改进程内的投影。
 */
export function omitDerivableStablePaths<T extends PathLinkedNode>(entries: readonly T[]): T[] {
  return entries.map((entry) => {
    if (entry.pathSegment === undefined || entry.stablePath === undefined) return entry;
    const { stablePath: _stablePath, ...rest } = entry;
    return rest as T;
  });
}

/**
 * 客户端：按 parentRef 链把每个条目的完整 stablePath 还原出来（原地写回，返回同一个数组）。
 * 已带 stablePath 的条目原样保留，所以对 `?paths=1` 的响应、或进程内投影重复调用都无害。
 *
 * 父条目在投影里总是先于子条目出现（ref-map 深度优先），但这里不依赖顺序：按需递归 + 记忆化。
 */
export function materializeStablePaths<T extends PathLinkedNode>(entries: T[]): Array<T & { stablePath: string }> {
  const byRef = new Map<string, T>();
  for (const entry of entries) if (entry.ref !== undefined) byRef.set(entry.ref, entry);
  const resolving = new Set<T>();
  const resolve = (entry: T): string | undefined => {
    if (typeof entry.stablePath === 'string') return entry.stablePath;
    if (entry.pathSegment === undefined || resolving.has(entry)) return undefined;
    resolving.add(entry);
    const parent = entry.parentRef !== undefined ? byRef.get(entry.parentRef) : undefined;
    const parentPath = parent ? resolve(parent) : undefined;
    resolving.delete(entry);
    const path = entry.pathSegment.startsWith('/') || parentPath === undefined
      ? entry.pathSegment
      : `${parentPath}/${entry.pathSegment}`;
    entry.stablePath = path;
    return path;
  };
  for (const entry of entries) resolve(entry);
  return entries as Array<T & { stablePath: string }>;
}
