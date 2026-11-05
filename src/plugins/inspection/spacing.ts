/**
 * 节点四条边的**边距**——「这一侧空了多远」（planning/290 §12 / §13）。
 *
 * **为什么住在 protocol 而不是 server**：它只是一组对
 * `ViewNode` 求值的纯函数，没有 IO、没有编排。放在这里之后 Web、server、CLI、MCP
 * 共用同一份实现 —— 而这正是 290 D2 当初删掉 `computeLayoutRelations` 的教训：
 * 那次是 server 与 Web 各写一份同口径实现，「迟早漂移」。
 *
 * 判据本身都不复杂（投影重叠、相交排除、取最近），**复杂的是口径要一致**：
 * 没有它，agent 只能把 `inspect snapshot --json` 倒出来用 jq 自己算，
 * 五个 agent 会算出五种间距。
 */
import type { EdgeInsets, Rect, ViewNode } from '../../contracts/visual/types.js';

/**
 * 这条边量到的是什么。**四个数不同质，所以必须判别**：
 * 「上面那个兄弟离我 12」与「父容器上边离我 12」是两件事，
 * 混在一起就是 290 从 D4 起一路在防的那种误读。
 */
export type SpacingFrom = 'sibling' | 'parent' | 'screen';

/**
 * 一条边的边距。**永远有值**——按 `兄弟 → 父容器那条边 → 屏幕那条边` 三级回退。
 *
 * 回退不是「拿个数糊弄」：问的本来就是「这一侧空了多远」，而挡住这一侧的东西
 * 可以是兄弟，也可以就是容器自己的边——CSS 里 padding 产生的正是后者。
 */
export interface SpacingEdge {
  /**
   * 净空。`from: 'sibling'` 时恒 ≥ 0（相交的兄弟不参与选举）；
   * `'parent'` / `'screen'` 时**可以为负**——子节点溢出容器是真事，
   * 夹到 0 就把线索抹了（iOS 的 `clipsToBounds` 默认 false，这是常态）。
   */
  gap: number;
  from: SpacingFrom;
  /** 这条边量到了谁。`'screen'` 时为 null——屏幕不是一个节点。 */
  runtimeId: string | null;
  /** 量到那个节点的类名，供消费方按各自策略做展示标签；`'screen'` 时为 null。 */
  className: string | null;
}

export interface NodeSpacing {
  top: SpacingEdge;
  right: SpacingEdge;
  bottom: SpacingEdge;
  left: SpacingEdge;
}

export interface NodeSpacingResult {
  /**
   * 四条边。整个为 `null` 只有一种情形：节点是 root（没有父）**且**拿不到屏幕边——
   * 这时四边无从量起，属于**结构上不存在**，不是「未采集」。
   */
  spacing: NodeSpacing | null;
  /**
   * 与自身相交、因而不参与四向选举的可见兄弟（runtimeId）。
   * 相交时「间距」没有意义（背景板、蒙层、热区比自己大的按钮都会命中），
   * 硬算会得到一个负数，比列出来更误导。
   */
  overlapping: string[];
}

/** SDK 都按 2 位小数上报，这里跟齐；顺带消掉浮点噪声。 */
function round2(value: number): number {
  return Math.round(value * 100) / 100;
}

function insets(top: number, right: number, bottom: number, left: number): EdgeInsets {
  return { top: round2(top), right: round2(right), bottom: round2(bottom), left: round2(left) };
}

/** 节点四边到父容器四边的距离。**负值如实为负**（子节点溢出父容器是真事）。 */
export function edgesToParent(frame: Rect, parentFrame: Rect): EdgeInsets {
  return insets(
    frame.y - parentFrame.y,
    parentFrame.x + parentFrame.w - (frame.x + frame.w),
    parentFrame.y + parentFrame.h - (frame.y + frame.h),
    frame.x - parentFrame.x,
  );
}

/** 节点四边到屏幕四边的距离。同样不夹负值。 */
export function edgesToScreen(frame: Rect, screenBounds: Rect): EdgeInsets {
  return insets(
    frame.y - screenBounds.y,
    screenBounds.x + screenBounds.w - (frame.x + frame.w),
    screenBounds.y + screenBounds.h - (frame.y + frame.h),
    frame.x - screenBounds.x,
  );
}

/**
 * 四条边的边距：**兄弟 → 父容器那条边 → 屏幕那条边**，取第一个拿得到的。
 *
 * 兄弟选举的口径（每一条都是踩得到的）：
 * - **只看同父兄弟**。全树找「视觉最近」更贴直觉，但会一路命中背景板、蒙层和祖先容器；
 *   同父兄弟可解释（「和它同一层的」），且与「到父容器」同一个坐标系。
 * - **必须有投影重叠才算这个方向的邻居**：只判「在上方」会把屏幕另一头的东西选进来。
 *   斜上方的兄弟两个方向都没有投影重叠，于是两个方向都不入选——这是对的。
 * - **与自身相交的兄弟不参与选举**，只记进 `overlapping`。
 * - 不可见（`state.visible === false`）与零尺寸的兄弟直接跳过。
 * - 同一方向有多个候选取 `gap` 最小；打平时取**子节点顺序在前**的那个（稳定，不随遍历顺序抖）。
 *
 * > 一个必然的重合：没有任何兄弟的独子节点，四条边会**恰好等于**「到父容器」的四个数。
 * > 这是回退设计的直接结果，不是 bug——两者说的确实是同一件事。
 */
export function computeNodeSpacing(
  node: ViewNode,
  parentNode: ViewNode | null,
  screenBounds: Rect | null,
): NodeSpacingResult {
  const siblings: Record<keyof NodeSpacing, SpacingEdge | null> =
    { top: null, right: null, bottom: null, left: null };
  const overlapping: string[] = [];

  if (parentNode) {
    const self = node.frame;
    const selfRight = self.x + self.w;
    const selfBottom = self.y + self.h;

    for (const sib of parentNode.children ?? []) {
      if (sib.identity.runtimeId === node.identity.runtimeId) continue;
      if (sib.state?.visible === false) continue;
      if (sib.frame.w <= 0 || sib.frame.h <= 0) continue;

      const sibRight = sib.frame.x + sib.frame.w;
      const sibBottom = sib.frame.y + sib.frame.h;
      const overlapX = Math.min(selfRight, sibRight) - Math.max(self.x, sib.frame.x);
      const overlapY = Math.min(selfBottom, sibBottom) - Math.max(self.y, sib.frame.y);

      if (overlapX > 0 && overlapY > 0) {
        overlapping.push(sib.identity.runtimeId);
        continue;
      }

      const consider = (side: keyof NodeSpacing, gap: number): void => {
        const current = siblings[side];
        // 严格小于 —— 打平时保留先遍历到的那个（子节点顺序）。
        if (current && current.gap <= round2(gap)) return;
        siblings[side] = {
          gap: round2(gap),
          from: 'sibling',
          runtimeId: sib.identity.runtimeId,
          className: sib.className,
        };
      };

      if (overlapX > 0 && sibBottom <= self.y) consider('top', self.y - sibBottom);
      if (overlapX > 0 && sib.frame.y >= selfBottom) consider('bottom', sib.frame.y - selfBottom);
      if (overlapY > 0 && sibRight <= self.x) consider('left', self.x - sibRight);
      if (overlapY > 0 && sib.frame.x >= selfRight) consider('right', sib.frame.x - selfRight);
    }
  }

  // **接缝上不回退到父边**（planning/290 §13.10）：`parentRelation === 'grafted'` 说明这条
  // 父子边是 merge 层证明出来的**语义**接缝（WebView / Flutter / 播放器语义子树挂在宿主 view 下），
  // 父子分属不同 backend，父的 frame 与子的 frame 不在同一套布局里 —— 量出来是大负数噪声。
  //
  // 真机实测（demo app，`CoowiseHybridSemanticRoot` 下的 LinearLayout）：
  // 回退到接缝父边是 `-68 / -37.2 / -311.73 / -22.07`，跳到屏幕边是 `40.4 / -7.4 / 29.7 / 7.4`。
  //
  // **兄弟选举不受影响**：同一个接缝下的兄弟彼此同属一棵子树、同一套坐标，照常参与。
  const parentIsSeam = node.parentRelation === 'grafted';
  const layoutParent = parentIsSeam ? null : parentNode;
  const fallbackEdges = layoutParent
    ? edgesToParent(node.frame, layoutParent.frame)
    : screenBounds
      ? edgesToScreen(node.frame, screenBounds)
      : null;
  if (!fallbackEdges) return { spacing: null, overlapping };

  const from: SpacingFrom = layoutParent ? 'parent' : 'screen';
  const runtimeId = layoutParent ? layoutParent.identity.runtimeId : null;
  const className = layoutParent ? layoutParent.className : null;
  const resolve = (side: keyof NodeSpacing): SpacingEdge =>
    siblings[side] ?? { gap: fallbackEdges[side], from, runtimeId, className };

  return {
    spacing: {
      top: resolve('top'),
      right: resolve('right'),
      bottom: resolve('bottom'),
      left: resolve('left'),
    },
    overlapping,
  };
}

// ─────────── 投影：给 CLI / MCP 的返回形状 ───────────

/**
 * 一条边的对外形状。`ref` 与 `runtimeId` **二选一**：解析得出 ref 就只给 ref，否则只给 runtimeId。
 * **不下发 `className`**：ref/runtimeId 已经能寻址，类名在同一份返回里本来就有。
 */
export interface SpacingEdgeProjection {
  gap: number;
  from: SpacingFrom;
  ref?: string;
  runtimeId?: string;
}

export interface NodeSpacingProjection {
  top: SpacingEdgeProjection;
  right: SpacingEdgeProjection;
  bottom: SpacingEdgeProjection;
  left: SpacingEdgeProjection;
  /**
   * 与自身相交、因而不参与四向选举的可见兄弟（ref 优先，退 runtimeId）。
   * 四条边现在恒有值，**这是返回里唯一还会「说不清楚」的地方**，所以给清单不给计数：
   * 计数只说「有东西挡着」，不说是什么，agent 还得再查一遍。空时整个键不下发。
   */
  overlapping?: string[];
}

function address(
  runtimeId: string | null,
  refByRuntimeId?: ReadonlyMap<string, string>,
): { ref: string } | { runtimeId: string } | Record<string, never> {
  if (runtimeId === null) return {};
  const ref = refByRuntimeId?.get(runtimeId);
  return ref !== undefined ? { ref } : { runtimeId };
}

/**
 * `computeNodeSpacing` 的结果 → 对外形状。**server 与 CLI 共用这一份** ——
 * CLI 的 `inspect detail` 是本地从 `rootView` 解析的（不走 nodes/:ref 端点），
 * 各写一份投影就会漂移（290 D2 的教训）。
 */
export function projectNodeSpacing(
  result: NodeSpacingResult,
  refByRuntimeId?: ReadonlyMap<string, string>,
): NodeSpacingProjection | null {
  const { spacing, overlapping } = result;
  if (!spacing) return null;
  const edge = (e: SpacingEdge): SpacingEdgeProjection =>
    ({ gap: e.gap, from: e.from, ...address(e.runtimeId, refByRuntimeId) });
  const overlapped = overlapping.map((id) => refByRuntimeId?.get(id) ?? id);
  return {
    top: edge(spacing.top),
    right: edge(spacing.right),
    bottom: edge(spacing.bottom),
    left: edge(spacing.left),
    ...(overlapped.length > 0 ? { overlapping: overlapped } : {}),
  };
}

/** 在树里定位一个 runtimeId 及其父节点。找不到返回 null。 */
export function findNodeWithParent(
  root: ViewNode | null,
  runtimeId: string,
): { node: ViewNode; parent: ViewNode | null } | null {
  if (!root) return null;
  const stack: Array<{ node: ViewNode; parent: ViewNode | null }> = [{ node: root, parent: null }];
  while (stack.length > 0) {
    const entry = stack.pop()!;
    if (entry.node.identity.runtimeId === runtimeId) return entry;
    for (const child of entry.node.children ?? []) stack.push({ node: child, parent: entry.node });
  }
  return null;
}
