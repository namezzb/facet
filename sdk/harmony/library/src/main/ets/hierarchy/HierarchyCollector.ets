import { AssociatedDataContribution, ViewDataRegistryCapture } from '../ViewDataProvider';
import { DisplayItem, RectPayload } from '../transport/MessageTypes';
import { window, UIContext } from '@kit.ArkUI';
import { ArkWebCollector } from './ArkWebCollector';
import { arkuiInputEvidence } from './ArkuiInputEvidence';
import { arkuiPaintEvidence, arkuiWindowPaintEvidence } from './ArkuiPaintEvidence';

class ParsedRect {
  x: number = 0;
  y: number = 0;
  width: number = 0;
  height: number = 0;

  constructor(x: number, y: number, width: number, height: number) {
    this.x = x;
    this.y = y;
    this.width = width;
    this.height = height;
  }
}

/** A converted node plus whether anything in it can reach the window surface. */
class Converted {
  item: DisplayItem;
  reaches: boolean;
  constructor(item: DisplayItem, reaches: boolean) {
    this.item = item;
    this.reaches = reaches;
  }
}

export class HierarchyCollector {
  private static screenResolution: number = 1.0;
  private static screenPhysicalWidth: number = 0;
  private static screenPhysicalHeight: number = 0;
  private static nextOid: number = 1;
  private static cachedItems: DisplayItem[] | null = null;
  private static cacheTimestamp: number = 0;
  private static readonly CACHE_TTL_MS: number = 200;
  private static windowBases: Map<number, number> = new Map<number, number>();
  private static nextWindowBase: number = 100000;
  private static captureContext: UIContext | undefined;
  private static captureWindowX: number = 0;
  private static captureWindowY: number = 0;
  // The window's own box in the same space as a node frame. 0 means the root
  // reported no size, and then nothing is ever treated as out of reach.
  private static viewportWidth: number = 0;
  private static viewportHeight: number = 0;
  private static lastWindows: window.Window[] = [];
  private static dataCapture: ViewDataRegistryCapture | undefined;

  static collect(minimal: boolean = false, inspectorTree?: Object, oidBase: number = 0, context?: UIContext, windowX: number = 0, windowY: number = 0, dataCapture?: ViewDataRegistryCapture): DisplayItem[] {
    const previousCapture = HierarchyCollector.dataCapture;
    HierarchyCollector.dataCapture = minimal ? undefined : dataCapture;
    try {
      HierarchyCollector.captureContext = context;
      HierarchyCollector.nextOid = oidBase + 1;
      HierarchyCollector.screenResolution = 1.0;
      HierarchyCollector.screenPhysicalWidth = 0;
      HierarchyCollector.screenPhysicalHeight = 0;

      const treeObj: Object = inspectorTree ?? getInspectorTree();
      if (!treeObj) {
        return [];
      }
      const rootMap = treeObj as Record<string, Object>;

      const resVal = HierarchyCollector.getNumberField(rootMap, '$resolution');
      if (resVal > 0) {
        HierarchyCollector.screenResolution = resVal;
      }
      const rootW = HierarchyCollector.getNumberField(rootMap, 'width');
      const rootH = HierarchyCollector.getNumberField(rootMap, 'height');
      if (rootW > 0 && rootH > 0) {
        HierarchyCollector.screenPhysicalWidth = rootW;
        HierarchyCollector.screenPhysicalHeight = rootH;
      }
      HierarchyCollector.viewportWidth = HierarchyCollector.screenPhysicalWidth / HierarchyCollector.screenResolution;
      HierarchyCollector.viewportHeight = HierarchyCollector.screenPhysicalHeight / HierarchyCollector.screenResolution;

      HierarchyCollector.captureWindowX = windowX / HierarchyCollector.screenResolution;
      HierarchyCollector.captureWindowY = windowY / HierarchyCollector.screenResolution;
      const rootItem = HierarchyCollector.convertNode(rootMap, true, minimal).item;
      const items = [rootItem];
      HierarchyCollector.cachedItems = items;
      HierarchyCollector.cacheTimestamp = Date.now();
      return items;
    } catch (e) {
      console.error('[FacetSDK] HierarchyCollector.collect error: ' + ((e as Error).message));
      return [];
    } finally {
      HierarchyCollector.dataCapture = previousCapture;
    }
  }

  /** Each window owns its UIContext; never duplicate the global main tree for subwindows. */
  static collectWindows(windows: window.Window[], minimal: boolean = false, dataCapture?: ViewDataRegistryCapture): DisplayItem[] {
    const items: DisplayItem[] = [];
    HierarchyCollector.lastWindows = windows;
    for (let i = 0; i < windows.length; i++) {
      try {
        const win = windows[i];
        const props = win.getWindowProperties();
        let base = HierarchyCollector.windowBases.get(props.id);
        if (base === undefined) {
          base = HierarchyCollector.nextWindowBase;
          HierarchyCollector.nextWindowBase += 100000;
          HierarchyCollector.windowBases.set(props.id, base);
        }
        const tree = JSON.parse(win.getUIContext().getFilteredInspectorTree()) as Object;
        const roots = HierarchyCollector.collect(minimal, tree, base, win.getUIContext(), props.windowRect.left, props.windowRect.top, dataCapture);
        if (HierarchyCollector.nextOid - base >= 100000) throw new Error('window node budget exceeded');
        for (const root of roots) {
          HierarchyCollector.offsetWindowTree(root, props.windowRect.left / HierarchyCollector.screenResolution,
            props.windowRect.top / HierarchyCollector.screenResolution);
          root.representedAsKeyWindow = i === 0;
          const facts: Record<string, Object> = {};
          facts['windowId'] = props.id;
          facts['windowTouchable'] = props.touchable;
          facts['windowFramePx'] = JSON.stringify(props.windowRect);
          facts['windowTreeSource'] = 'UIContext.getFilteredInspectorTree';
          root.properties = facts;
          const input: Record<string, Object> = {}; input['collector'] = 'arkui-window'; input['windowId'] = props.id;
          if (typeof props.touchable === 'boolean') input['touchable'] = props.touchable;
          root.arkuiInput = input;
          if (!minimal) {
            const order = root.paintEvidence?.['childOrder'] as Record<string, Object> | undefined;
            root.paintEvidence = arkuiWindowPaintEvidence(root.frame, root.subitems.length, props.isRoundCorner === false, order?.['state'] === 'known');
          }
          items.push(root);
        }
      } catch (error) {
        console.warn('[FacetSDK] window tree unavailable: ' + (error as Error).message);
      }
    }
    HierarchyCollector.cachedItems = items;
    HierarchyCollector.cacheTimestamp = Date.now();
    return items;
  }

  private static offsetWindowTree(item: DisplayItem, x: number, y: number): void {
    item.frame = { x: item.frame.x + x, y: item.frame.y + y, width: item.frame.width, height: item.frame.height };
    const mapping = item.paintEvidence?.['localToScreen'] as Record<string, Object> | undefined;
    if (mapping?.['state'] === 'known') { const matrix = mapping['value'] as number[]; matrix[4] += x; matrix[5] += y; }
    for (const child of item.subitems) HierarchyCollector.offsetWindowTree(child, x, y);
  }

  private static collectCached(): DisplayItem[] {
    if (HierarchyCollector.cachedItems !== null &&
      (Date.now() - HierarchyCollector.cacheTimestamp) < HierarchyCollector.CACHE_TTL_MS) {
      return HierarchyCollector.cachedItems;
    }
    return HierarchyCollector.lastWindows.length > 0 ? HierarchyCollector.collectWindows(HierarchyCollector.lastWindows) : HierarchyCollector.collect();
  }

  static findItem(oid: number | undefined, runtimeId: string | undefined): DisplayItem | null {
    const items = HierarchyCollector.collectCached();
    return HierarchyCollector.findInTree(items, oid, runtimeId);
  }

  /** Re-collect and resolve the deepest visible Inspector node at a logical screen point. */
  static hitTest(x: number, y: number): DisplayItem[] {
    const hits: DisplayItem[] = [];
    const items = HierarchyCollector.lastWindows.length > 0 ? HierarchyCollector.collectWindows(HierarchyCollector.lastWindows) : HierarchyCollector.collect();
    HierarchyCollector.hitTestRecursive(items, x, y, hits);
    return hits;
  }

  private static hitTestRecursive(items: DisplayItem[], x: number, y: number, hits: DisplayItem[]): void {
    for (const item of items) {
      if (item.isHidden || item.alpha <= 0.01) continue;
      const frame = item.frame;
      if (x < frame.x || x >= frame.x + frame.width || y < frame.y || y >= frame.y + frame.height) continue;
      hits.push(item);
      HierarchyCollector.hitTestRecursive(item.subitems, x, y, hits);
    }
  }

  private static findInTree(items: DisplayItem[], oid: number | undefined, runtimeId: string | undefined): DisplayItem | null {
    for (const item of items) {
      if (oid !== undefined && item.oid === oid) return item;
      if (runtimeId !== undefined && `@harmony${item.source ? '-' + item.source : ''}-${item.oid}` === runtimeId) return item;
      const found = HierarchyCollector.findInTree(item.subitems, oid, runtimeId);
      if (found) return found;
    }
    return null;
  }

  private static getStringField(map: Record<string, Object>, key: string): string {
    const val = map[key];
    if (val === undefined || val === null) {
      return '';
    }
    return String(val);
  }

  /** Inspector 属性既有 boolean，也有 "true"/"false"；缺失或非法值不能冒充 false。 */
  private static getBooleanField(map: Record<string, Object>, key: string): boolean | undefined {
    const value = map[key];
    if (typeof value === 'boolean') return value as boolean;
    if (typeof value === 'string') {
      const text = (value as string).trim();
      if (text === 'true') return true;
      if (text === 'false') return false;
    }
    return undefined;
  }

  /**
   * planning/290 —— `$attrs` 里的长度可能是数字，也可能是 "8.00vp" 这种带单位的字符串。
   *
   * **只认 vp（以及等价的裸数字），别的单位一律返回 NaN 让上层整条不报**
   * （2026-09-03，290 §13）。原实现是一句 `parseFloat`，完全不看单位 ——
   * 而优酷鸿蒙生产代码里 `.margin({ top: '5%' })` 与 `'20px'` 都真的在写：
   *
   * - `parseFloat('5%')  = 5`  → 报成 5vp，360vp 宽父容器上真值是 18vp；
   * - `parseFloat('20px')= 20` → 报成 20vp，3.25x 设备上真值约 6.2vp。
   *
   * 这比采不到更糟：**它给的是一个看起来完全合理的错数**，消费方无从分辨。
   * 百分比要拿包含块尺寸才能解、px 要拿 density 才能换算，采集侧两样都没有，
   * 所以这里的口径是**宁缺毋滥**。
   *
   * `'0vp'` / `0` 是合法的零，照常返回 0，不要跟「认不出」混为一谈。
   *
   * **「这条边压根没给」不归这里管**（那是 `edgeOrZero`）：优酷鸿蒙里
   * `.margin({ top: 12 })` 这种只写一两条边的占绝大多数，把缺席也当成 NaN
   * 会把它们全部丢掉。
   */
  private static parseLength(val: Object | undefined): number {
    if (val === undefined || val === null) {
      return Number.NaN;
    }
    if (typeof val === 'number') {
      // $attrs 里的裸数字就是 vp。
      return val as number;
    }
    if (typeof val !== 'string') {
      return Number.NaN;
    }
    const raw: string = (val as string).trim();
    // 裸数字 or 显式 vp；其余（% / px / fp / lpx / 表达式…）一律不认。
    const matched: RegExpMatchArray | null = raw.match(/^(-?\d+(?:\.\d+)?)(vp)?$/);
    if (matched === null) {
      return Number.NaN;
    }
    const num: number = parseFloat(matched[1]);
    return isNaN(num) ? Number.NaN : num;
  }

  /** 四边对象里缺席的那条边按 0 算（`.margin({ top: 12 })` 是最常见的写法）；给了但认不出才是 NaN。 */
  private static edgeOrZero(obj: Record<string, Object>, key: string): number {
    const val = obj[key];
    if (val === undefined || val === null) {
      return 0;
    }
    return HierarchyCollector.parseLength(val);
  }

  /**
   * planning/290 Phase 2 —— 读 `$attrs` 里的 padding / margin。
   *
   * ArkUI 这两个属性有两种形态：统一值（数字或 "8.00vp"）与四边对象。
   * 返回顺序 `[top, right, bottom, left]`，与 wire 字段一致。
   *
   * 两种情况返回 undefined（整条不报）：
   * - **任意一边的单位认不出**（`parseLength` 给 NaN，见那里的注释）——
   *   报一半会拼出一个四边不自洽的框，比不报更难查；
   * - **四边全 0**。这条是**噪声抑制的启发式，不是语义判断**：`$attrs` 大概率给每个
   *   没设过 padding 的组件也带一个 0，全报上来会让树上每个节点都挂一圈 `0 0 0 0`
   *   （iOS 那边「默认 8pt 抑制」是同一类取舍，见 290 §11.2-B）。
   *   **代价明写**：显式写了 `.padding(0)` 的组件会被当成没设过 —— 要分辨这一层，
   *   得先在真机上确认 `$attrs` 到底给不给未设置的属性，那需要设备（290 §13）。
   */
  private static readEdgeAttr(attrs: Record<string, Object>, key: string): number[] | undefined {
    const val = attrs[key];
    if (val === undefined || val === null) {
      return undefined;
    }
    let t = 0;
    let r = 0;
    let b = 0;
    let l = 0;
    // ArkUI 的 `$attrs` 对同一类属性有三种形态，而且**同一个 key 在不同属性上还不一样**：
    // `padding` 给的是对象，`margin` 给的却是一串 **JSON 文本**
    // （`"{\"top\":\"4.00vp\",\"right\":\"8.00vp\",…}"`，2026-08-31 真机 hilog 实测）。
    // 原来只按 `typeof === 'string'` 判成统一值，整串 JSON 被 parseLength 解成 0，
    // 四边全 0 于是返回 undefined —— **鸿蒙的 margin 从来没采到过**，
    // 而症状看起来像「demo 没用 .margin()」（290 §11.4 曾照此误判）。
    let resolved: Object = val;
    if (typeof val === 'string' && (val as string).trim().startsWith('{')) {
      try {
        resolved = JSON.parse(val as string) as Object;
      } catch (e) {
        return undefined;
      }
    }
    if (typeof resolved === 'number' || typeof resolved === 'string') {
      const uniform = HierarchyCollector.parseLength(resolved);
      t = uniform;
      r = uniform;
      b = uniform;
      l = uniform;
    } else {
      const obj = resolved as Record<string, Object>;
      t = HierarchyCollector.edgeOrZero(obj, 'top');
      r = HierarchyCollector.edgeOrZero(obj, 'right');
      b = HierarchyCollector.edgeOrZero(obj, 'bottom');
      l = HierarchyCollector.edgeOrZero(obj, 'left');
    }
    if (isNaN(t) || isNaN(r) || isNaN(b) || isNaN(l)) {
      return undefined;
    }
    if (t === 0 && r === 0 && b === 0 && l === 0) {
      return undefined;
    }
    return [t, r, b, l];
  }

  private static getNumberField(map: Record<string, Object>, key: string): number {
    const val = map[key];
    if (val === undefined || val === null) {
      return 0;
    }
    const num = Number(val);
    if (isNaN(num)) {
      return 0;
    }
    return num;
  }

  /**
   * Parse $rect: "[x1, y1],[x2, y2]" where (x1,y1) is top-left, (x2,y2) is bottom-right.
   * Coordinates are in physical pixels.
   */
  private static parseInspectorRect(rectStr: string): ParsedRect | null {
    if (!rectStr || rectStr.length === 0) {
      return null;
    }
    try {
      const cleaned = rectStr.replace(/ /g, '');
      const parts = cleaned.split('],[');
      if (parts.length !== 2) {
        return null;
      }
      const firstPart = parts[0].replace('[', '');
      const secondPart = parts[1].replace(']', '');
      const firstNums = firstPart.split(',');
      const secondNums = secondPart.split(',');
      if (firstNums.length !== 2 || secondNums.length !== 2) {
        return null;
      }
      const x1 = parseFloat(firstNums[0]);
      const y1 = parseFloat(firstNums[1]);
      const x2 = parseFloat(secondNums[0]);
      const y2 = parseFloat(secondNums[1]);
      if (isNaN(x1) || isNaN(y1) || isNaN(x2) || isNaN(y2)) {
        return null;
      }
      return new ParsedRect(x1, y1, x2 - x1, y2 - y1);
    } catch (e) {
      return null;
    }
  }

  private static getChildren(map: Record<string, Object>): Record<string, Object>[] {
    const children = map['$children'];
    if (children === undefined || children === null) {
      return [];
    }
    return children as Record<string, Object>[];
  }

  private static resolvePaintFrame(nodeMap: Record<string, Object>, frame: RectPayload, alpha: number): string | undefined {
    try {
      const id = nodeMap['$ID'];
      if (typeof id !== 'number' || !HierarchyCollector.captureContext) return 'arkui-native-binding-unobserved';
      const node = HierarchyCollector.captureContext.getFrameNodeByUniqueId(id);
      if (!node || !node.isAttached() || node.getNodeType() !== nodeMap['$type'] || typeof node.getNodePropertyValue !== 'function') return 'arkui-native-binding-unobserved';
      const size = node.getMeasuredSize(), position = node.getPositionToScreenWithTransform(), density = HierarchyCollector.screenResolution;
      if (![size.width, size.height, position.x, position.y].every((v: number): boolean => Number.isFinite(v))) return 'arkui-native-geometry-unobserved';
      // Inspector rounds physical rectangle edges; only use it as an identity/staleness check.
      // The proof below uses the actual native dimensions, never this rounded envelope.
      const tolerance = 1 / density + 0.00001;
      if (Math.abs(size.width / density - frame.width) > tolerance || Math.abs(size.height / density - frame.height) > tolerance
        || Math.abs(position.x - HierarchyCollector.captureWindowX - frame.x) > tolerance || Math.abs(position.y - HierarchyCollector.captureWindowY - frame.y) > tolerance) return 'arkui-frame-mismatch:' + JSON.stringify([size.width, size.height, position.x, position.y, frame.x, frame.y, frame.width, frame.height, density]);
      const rotation = node.getNodePropertyValue(AnimationPropertyType.ROTATION), translation = node.getNodePropertyValue(AnimationPropertyType.TRANSLATION);
      const scale = node.getNodePropertyValue(AnimationPropertyType.SCALE), opacity = node.getNodePropertyValue(AnimationPropertyType.OPACITY);
      const valid = rotation.length === 3 && rotation.every((v: number): boolean => v === 0)
        && translation.length === 2 && translation.every((v: number): boolean => v === 0)
        && scale.length === 2 && scale.every((v: number): boolean => v === 1)
        && opacity.length === 1 && Number.isFinite(opacity[0]) && (alpha === 1 ? opacity[0] === 1 : Math.abs(opacity[0] - alpha) < 0.000001);
      if (valid) { frame.x = position.x - HierarchyCollector.captureWindowX; frame.y = position.y - HierarchyCollector.captureWindowY; frame.width = size.width / density; frame.height = size.height / density; return undefined; }
      return 'arkui-runtime-transform-or-opacity:' + JSON.stringify([rotation, translation, scale, opacity, [alpha]]);
    } catch (error) { return 'arkui-native-getter-failed'; }
  }

  /**
   * Whether this box overlaps the window surface at all. An unmeasured window
   * (width or height 0) makes every node in reach: a skip must rest on an
   * observation, never on a missing one.
   */
  private static reachesWindow(frame: RectPayload): boolean {
    if (!(HierarchyCollector.viewportWidth > 0) || !(HierarchyCollector.viewportHeight > 0)) return true;
    if (![frame.x, frame.y, frame.width, frame.height].every((n: number): boolean => Number.isFinite(n))) return true;
    return frame.x < HierarchyCollector.viewportWidth && frame.y < HierarchyCollector.viewportHeight
      && frame.x + frame.width > 0 && frame.y + frame.height > 0;
  }

  private static collectAssociatedData(nodeMap: Record<string, Object>, oid: number,
    ancestorOids: number[]): AssociatedDataContribution | undefined {
    const capture = HierarchyCollector.dataCapture;
    if (!capture?.enabled) return undefined;
    const context = HierarchyCollector.captureContext;
    const uniqueId = nodeMap['$ID'];
    if (!context || typeof uniqueId !== 'number' || !Number.isInteger(uniqueId) || uniqueId < 0) {
      capture.context.nativeBindingMisses++;
      return undefined;
    }
    try {
      const node = context.getFrameNodeByUniqueId(uniqueId);
      if (!node || !node.isAttached() || node.getUniqueId() !== uniqueId || node.getNodeType() !== nodeMap['$type']) {
        capture.context.nativeBindingMisses++;
        return undefined;
      }
      capture.context.nativeBindings++;
      return capture.query({ oid: oid, uniqueId: uniqueId, frameNode: node, uiContext: context, ancestorOids: ancestorOids });
    } catch (_) {
      capture.context.nativeBindingMisses++;
      return undefined;
    }
  }

  private static convertNode(
    nodeMap: Record<string, Object>,
    isRoot: boolean,
    minimal: boolean = false,
    ancestorOids: number[] = []
  ): Converted {
    const scale = HierarchyCollector.screenResolution;
    const oid = HierarchyCollector.nextOid;
    HierarchyCollector.nextOid++;

    const nodeType = HierarchyCollector.getStringField(nodeMap, '$type');
    const typeName = nodeType.length > 0 ? nodeType : 'Unknown';
    const associatedData = HierarchyCollector.collectAssociatedData(nodeMap, oid, ancestorOids);

    // Visibility and alpha from $attrs
    const attrsObj = nodeMap['$attrs'];
    let isHidden = false;
    let alpha = 1.0;
    if (attrsObj !== undefined && attrsObj !== null) {
      const attrs = attrsObj as Record<string, Object>;
      const visibility = HierarchyCollector.getStringField(attrs, 'visibility');
      isHidden = visibility === 'Visibility.Hidden' || visibility === 'Visibility.None';
      const opacity = attrs['opacity'];
      const opacityText = opacity === undefined || opacity === null ? '' : String(opacity).trim();
      if (/^(?:\d+(?:\.\d+)?|\.\d+)$/.test(opacityText)) {
        const opacityVal = Number(opacityText);
        if (Number.isFinite(opacityVal) && opacityVal >= 0 && opacityVal <= 1) alpha = opacityVal;
      }
    }

    // Parse rect
    let nodeRect: ParsedRect | null = null;
    const rectStr = HierarchyCollector.getStringField(nodeMap, '$rect');
    if (rectStr.length > 0) {
      nodeRect = HierarchyCollector.parseInspectorRect(rectStr);
    } else if (isRoot) {
      const rootWidth = HierarchyCollector.getNumberField(nodeMap, 'width');
      const rootHeight = HierarchyCollector.getNumberField(nodeMap, 'height');
      if (rootWidth > 0 && rootHeight > 0) {
        nodeRect = new ParsedRect(0, 0, rootWidth, rootHeight);
      }
    }

    // Build frame (absolute window coordinates, logical pixels)
    let frameX = 0;
    let frameY = 0;
    let frameW = 0;
    let frameH = 0;
    if (nodeRect) {
      frameX = nodeRect.x / scale;
      frameY = nodeRect.y / scale;
      frameW = nodeRect.width / scale;
      frameH = nodeRect.height / scale;
    }

    const frame: RectPayload = { x: frameX, y: frameY, width: frameW, height: frameH };
    const bounds: RectPayload = { x: 0, y: 0, width: frameW, height: frameH };

    // Keep off-screen ancestors: clip(false) descendants may still paint on-screen.
    const children = HierarchyCollector.getChildren(nodeMap);

    // Sort by zIndex
    const sortedChildren: Record<string, Object>[] = [];
    for (const child of children) {
      sortedChildren.push(child);
    }
    sortedChildren.sort((a: Record<string, Object>, b: Record<string, Object>): number => {
      const aAttrs = a['$attrs'] as Record<string, Object> | undefined;
      const bAttrs = b['$attrs'] as Record<string, Object> | undefined;
      const aZ = aAttrs ? HierarchyCollector.getNumberField(aAttrs as Record<string, Object>, 'zIndex') : 0;
      const bZ = bAttrs ? HierarchyCollector.getNumberField(bAttrs as Record<string, Object>, 'zIndex') : 0;
      return aZ - bZ;
    });

    const subitems: DisplayItem[] = [];
    let descendantReaches = false;
    const childAncestors = sortedChildren.length > 0 && HierarchyCollector.dataCapture?.enabled
      ? ancestorOids.concat([oid]) : ancestorOids;
    for (const child of sortedChildren) {
      const converted = HierarchyCollector.convertNode(child, false, minimal, childAncestors);
      subitems.push(converted.item);
      if (converted.reaches) descendantReaches = true;
    }
    // A clip(false) descendant can paint outside its parent's box, so reach is
    // decided by the whole subtree and never by this node's frame alone.
    const reaches = isRoot || descendantReaches || HierarchyCollector.reachesWindow(frame);

    const item: DisplayItem = {
      cls: typeName,
      oid: oid,
      frame: frame,
      bounds: bounds,
      alpha: alpha,
      isHidden: isHidden,
      subitems: subitems,
    };

    if (associatedData !== undefined) {
      item.associatedData = associatedData.categories;
      item.associatedDataScope = associatedData.scope;
    }

    if (reaches && attrsObj !== undefined && attrsObj !== null) item.arkuiInput = arkuiInputEvidence(attrsObj as Record<string, Object>);

    // Web 的绘制内容由 ArkWeb 采集器独立采走。先取一次，绘制证据与 domEvidence 共用：
    // 「这个组件自己画的东西看不看得懂」这个问题，在内容被别处采走时已经有答案了。
    let webId = '';
    let dom: Record<string, Object> | undefined = undefined;
    if (!minimal && typeName === 'Web' && attrsObj !== undefined && attrsObj !== null) {
      webId = HierarchyCollector.getStringField(attrsObj as Record<string, Object>, 'id');
      if (webId.length > 0) dom = ArkWebCollector.domEvidence(webId, frame, scale, HierarchyCollector.captureContext);
    }

    if (!minimal) {
      const orderKnown = children.every((child: Record<string, Object>): boolean => {
        const attrs = child['$attrs'] as Record<string, Object> | undefined;
        return attrs !== undefined && typeof attrs['zIndex'] === 'number' && Number.isFinite(attrs['zIndex']);
      });
      if (attrsObj !== undefined && attrsObj !== null) {
        const paintFrame: RectPayload = { x: frame.x, y: frame.y, width: frame.width, height: frame.height };
        const geometryError = nodeRect !== null ? HierarchyCollector.resolvePaintFrame(nodeMap, paintFrame, alpha) : 'arkui-frame-unobserved';
        item.paintEvidence = arkuiPaintEvidence(attrsObj as Record<string, Object>, typeName, paintFrame, scale, subitems.length, orderKnown, geometryError === undefined, reaches, dom !== undefined);
        if (geometryError) { const reason: Record<string, Object> = {}; reason['state'] = 'unknown'; reason['reason'] = geometryError; item.paintEvidence['localToScreen'] = reason; }
      }
      else if (isRoot) item.paintEvidence = arkuiWindowPaintEvidence(frame, subitems.length, false, orderKnown);
    }

    // Extract optional attributes
    if (attrsObj !== undefined && attrsObj !== null) {
      const attrs = attrsObj as Record<string, Object>;

      const idAttr = HierarchyCollector.getStringField(attrs, 'id');
      if (idAttr.length > 0) {
        item.accessibilityIdentifier = idAttr;
        if (!minimal && typeName === 'Web') {
          const subtree = ArkWebCollector.subtree(idAttr, frame, scale);
          if (subtree !== null) item.subitems = subtree;
          item.domEvidence = dom;
        }
      }

      // TextInput/TextArea 的 Inspector 当前值是 text，placeholder 必须独立保留。
      let textContent = '';
      const label = HierarchyCollector.getStringField(attrs, 'label');
      const content = HierarchyCollector.getStringField(attrs, 'content');
      const isInput = typeName === 'TextInput' || typeName === 'TextArea' || typeName === 'Search';
      if (isInput) {
        const inputText = attrs['text'];
        const inputValue = attrs['value'];
        if (typeof inputText === 'string') {
          item.value = inputText as string;
        } else if (typeof inputValue === 'string') {
          item.value = inputValue as string;
        }
        if (typeof attrs['placeholder'] === 'string') {
          item.placeholder = attrs['placeholder'] as string;
        }
        textContent = item.value ?? '';
      } else if (label.length > 0) {
        textContent = label;
      } else if (content.length > 0) {
        textContent = content;
      }
      if (textContent.length > 0) {
        item.text = textContent;
      }

      item.enabled = HierarchyCollector.getBooleanField(attrs, 'enabled');
      item.focused = HierarchyCollector.getBooleanField(attrs, 'focused');
      item.focusable = HierarchyCollector.getBooleanField(attrs, 'focusable');
      // 只转发 Inspector 实际给出的能力/编辑状态，不把 focused 或组件类型当作 editable。
      item.editable = HierarchyCollector.getBooleanField(attrs, 'editable');
      item.editing = HierarchyCollector.getBooleanField(attrs, 'editing');

      if (attrs['onClick'] !== undefined) {
        item.click = true;
      }

      if (attrs['onLongPress'] !== undefined) {
        item.longClick = true;
      }

      const accessibilityText = HierarchyCollector.getStringField(attrs, 'accessibilityText');
      const accessibilityDesc = HierarchyCollector.getStringField(attrs, 'accessibilityDescription');
      if (accessibilityText.length > 0) {
        item.accessibilityLabel = accessibilityText;
      } else if (accessibilityDesc.length > 0) {
        item.accessibilityLabel = accessibilityDesc;
      }

      item.selected = HierarchyCollector.getBooleanField(attrs, 'selected');

      if (!minimal) {
        const bgColor = HierarchyCollector.getStringField(attrs, 'backgroundColor');
        if (bgColor.length > 0) {
          item.backgroundColor = bgColor;
        }

        const fontSize = HierarchyCollector.getNumberField(attrs, 'fontSize');
        if (fontSize > 0) {
          item.textSize = fontSize;
        }

        const fontColor = HierarchyCollector.getStringField(attrs, 'fontColor');
        if (fontColor.length > 0) {
          item.textColor = fontColor;
        }

        const fontWeight = HierarchyCollector.getStringField(attrs, 'fontWeight');
        if (fontWeight.length > 0) {
          item.textWeight = HierarchyCollector.parseFontWeight(fontWeight);
        }

        const maxLines = HierarchyCollector.getNumberField(attrs, 'maxLines');
        if (maxLines > 0) {
          item.textMaxLines = maxLines;
        }

        const textAlign = HierarchyCollector.getStringField(attrs, 'textAlign');
        if (textAlign.length > 0) {
          item.textAlignment = textAlign;
        }

        const borderRadius = HierarchyCollector.getNumberField(attrs, 'borderRadius');
        if (borderRadius > 0) {
          item.cornerRadius = borderRadius;
        }

        const fontFamily = HierarchyCollector.getStringField(attrs, 'fontFamily');
        if (fontFamily.length > 0) {
          item.textFont = fontFamily;
        }

        const lineHeightVal = HierarchyCollector.getNumberField(attrs, 'lineHeight');
        if (lineHeightVal > 0) {
          item.lineHeight = lineHeightVal;
        }

        item.clipsToBounds = HierarchyCollector.getBooleanField(attrs, 'clip');

        const zIndexVal = HierarchyCollector.getNumberField(attrs, 'zIndex');
        if (zIndexVal !== 0) {
          item.elevation = zIndexVal;
        }

        const rotateVal = attrs['rotate'];
        if (rotateVal !== undefined && rotateVal !== null) {
          if (typeof rotateVal === 'number') {
            item.rotation = rotateVal as number;
          } else {
            const rotateObj = rotateVal as Record<string, Object>;
            const angle = HierarchyCollector.getNumberField(rotateObj, 'angle');
            if (angle !== 0) {
              item.rotation = angle;
            }
          }
        }

        const scaleVal = attrs['scale'];
        if (scaleVal !== undefined && scaleVal !== null) {
          const scaleObj = scaleVal as Record<string, Object>;
          const sx = HierarchyCollector.getNumberField(scaleObj, 'x');
          const sy = HierarchyCollector.getNumberField(scaleObj, 'y');
          if (sx !== 0) {
            item.scaleX = sx;
          }
          if (sy !== 0) {
            item.scaleY = sy;
          }
        }

        // planning/290 §11.2-C —— 原来这里 `typeof === 'number'` 之外一律当四边对象、
        // 且只取 `top`：`"1.00vp"` 这种字符串形态被丢成 0，`{ bottom: 1 }` 这种
        // 只画一条分隔线的写法被丢成「没有边框」。改走 readEdgeAttr（它认数字 / 字符串 /
        // 四边对象三种形态），四边同宽时仍只发单值 `borderWidth`，不重复占 wire。
        const borderVals = HierarchyCollector.readEdgeAttr(attrs, 'borderWidth');
        if (borderVals !== undefined) {
          const t = borderVals[0];
          const r = borderVals[1];
          const b = borderVals[2];
          const l = borderVals[3];
          if (t === r && r === b && b === l) {
            item.borderWidth = t;
          } else {
            item.borderWidthTop = t;
            item.borderWidthRight = r;
            item.borderWidthBottom = b;
            item.borderWidthLeft = l;
          }
        }

        const borderColorVal = attrs['borderColor'];
        if (borderColorVal !== undefined && borderColorVal !== null) {
          if (typeof borderColorVal === 'string') {
            item.borderColor = borderColorVal as string;
          } else {
            const bcObj = borderColorVal as Record<string, Object>;
            const topBC = HierarchyCollector.getStringField(bcObj, 'top');
            if (topBC.length > 0) {
              item.borderColor = topBC;
            }
          }
        }

        // planning/290 Phase 2 —— ArkUI 是三端里唯一同时给得出真 padding 和真 margin 的。
        const paddingVals = HierarchyCollector.readEdgeAttr(attrs, 'padding');
        if (paddingVals !== undefined) {
          item.paddingTop = paddingVals[0];
          item.paddingRight = paddingVals[1];
          item.paddingBottom = paddingVals[2];
          item.paddingLeft = paddingVals[3];
        }
        const marginVals = HierarchyCollector.readEdgeAttr(attrs, 'margin');
        if (marginVals !== undefined) {
          item.marginTop = marginVals[0];
          item.marginRight = marginVals[1];
          item.marginBottom = marginVals[2];
          item.marginLeft = marginVals[3];
        }
      }
    }

    // Scrollable types
    if (typeName === 'Scroll' || typeName === 'List' || typeName === 'Grid' || typeName === 'WaterFlow') {
      item.scrollable = true;
      if (attrsObj !== undefined && attrsObj !== null) {
        const scrollAttrs = attrsObj as Record<string, Object>;
        if (typeName === 'Scroll') {
          const sd = HierarchyCollector.getStringField(scrollAttrs, 'scrollDirection');
          item.scrollDirection = sd.length > 0 ? sd : 'vertical';
        } else if (typeName === 'List') {
          const ld = HierarchyCollector.getStringField(scrollAttrs, 'listDirection');
          item.scrollDirection = (ld === 'Axis.Horizontal') ? 'horizontal' : 'vertical';
        } else {
          item.scrollDirection = 'vertical';
        }
      }
    }

    return new Converted(item, reaches);
  }

  private static parseFontWeight(weight: string): number {
    if (weight === 'Lighter') return 100;
    if (weight === 'Normal') return 400;
    if (weight === 'Regular') return 400;
    if (weight === 'Medium') return 500;
    if (weight === 'Bold') return 700;
    if (weight === 'Bolder') return 900;
    return 400;
  }
}
