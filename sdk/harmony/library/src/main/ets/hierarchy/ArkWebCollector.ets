import { UIContext } from '@kit.ArkUI';
import { arkWebHostMapping } from './ArkWebHostMapping';
import { webview } from '@kit.ArkWeb';
import { DisplayItem, RectPayload } from '../transport/MessageTypes';
import { FacetDomScripts } from './FacetDomScripts';

class WebBinding {
  id: string;
  controller: webview.WebviewController;
  webId: number;
  base: number;
  result: Record<string, Object> | null = null;
  constructor(id: string, controller: webview.WebviewController, base: number) {
    this.id = id; this.controller = controller; this.webId = controller.getWebId(); this.base = base;
  }
}

/** Bind a real ArkWeb controller to its ArkUI id; no global controller-enumeration API exists. */
export class ArkWebCollector {
  private static bindings: Map<string, WebBinding> = new Map<string, WebBinding>();
  private static namespace: number = 0;
  private static generation: number = 0;
  private static enabled: boolean = false;

  static setEnabled(enabled: boolean): void {
    ArkWebCollector.enabled = enabled;
    ArkWebCollector.generation += 1;
    ArkWebCollector.bindings.forEach((binding: WebBinding): void => { binding.result = null; });
  }

  static register(id: string, controller: webview.WebviewController): () => void {
    if (!id.trim()) throw new Error('ArkWeb inspector id is required');
    const prior = ArkWebCollector.bindings.get(id);
    if (prior && prior.controller !== controller) throw new Error('ArkWeb inspector id is already registered');
    // 同一个 id + controller 重复注册时**复用原有的 oid 区段**，不再新占一个 namespace 槽：
    // namespace 只增不减，而页面反复创建/销毁 WebView（SPA 壳内导航）会把 1024 个槽耗成
    // 生命周期上限。同一个 id + 同一个 controller 本来就是同一个 WebView，共用身份空间是对的。
    //
    // 但**仍然新建 binding 对象**：反注册闭包靠 `bindings.get(id) === binding` 判断身份，
    // 复用旧对象会让一个迟到的旧 cleanup 把活着的绑定删掉（arkweb-collector 有用例守这个）。
    //
    // 也**不回收** namespace 值：oid 区段编码着节点身份，回收后新绑定会与旧 runtimeId
    // 撞号，那比耗尽更难查。
    let base: number;
    if (prior) base = prior.base;
    else {
      if (++ArkWebCollector.namespace > 1024) throw new Error('ArkWeb identity namespace limit reached');
      base = 0x7A000000 + ArkWebCollector.namespace * 65536;
    }
    const binding = new WebBinding(id, controller, base);
    ArkWebCollector.bindings.set(id, binding);
    return (): void => { if (ArkWebCollector.bindings.get(id) === binding) ArkWebCollector.bindings.delete(id); };
  }

  static async prefetch(): Promise<void> {
    if (!ArkWebCollector.enabled) return;
    const generation = ++ArkWebCollector.generation;
    const deadline = Date.now() + 1500;
    const tasks: Promise<void>[] = [];
    ArkWebCollector.bindings.forEach((binding: WebBinding) => {
      binding.result = null;
      tasks.push(ArkWebCollector.capture(binding, generation, deadline));
    });
    let timer: number = -1;
    await Promise.race([Promise.all(tasks).then((): void => {}), new Promise<void>((resolve) => {
      timer = setTimeout(resolve, 1500);
    })]);
    if (timer !== -1) clearTimeout(timer);
  }

  private static async capture(binding: WebBinding, generation: number, deadline: number): Promise<void> {
    try {
      if (binding.controller.getWebId() !== binding.webId) return;
      const text = await binding.controller.runJavaScript(FacetDomScripts.walk);
      let result = JSON.parse(text) as Object;
      if (typeof result === 'string') result = JSON.parse(result as string) as Object;
      if (Date.now() <= deadline && generation === ArkWebCollector.generation && ArkWebCollector.bindings.get(binding.id) === binding
        && binding.controller.getWebId() === binding.webId) binding.result = result as Record<string, Object>;
    } catch (error) { console.warn('[FacetSDK] ArkWeb capture unavailable: ' + (error as Error).message); }
  }

  static subtree(id: string, host: RectPayload, density: number): DisplayItem[] | null {
    if (!ArkWebCollector.enabled) return null;
    const binding = ArkWebCollector.bindings.get(id);
    const result = binding?.result;
    if (!binding || !result || density <= 0) return null;
    const root = result['root'] as Record<string, Object> | undefined;
    const dpr = Number(result['dpr']);
    if (!root || !Number.isFinite(dpr) || dpr <= 0) return null;
    const node = ArkWebCollector.convert(root, host, dpr / density, binding.base, 0);
    if (!node) return null;
    const debug: Record<string, string> = node.webviewDebug ?? {};
    debug['captureNodeCount'] = String(result['count']);
    debug['captureTruncated'] = String(result['truncated']);
    debug['captureDurationMs'] = String(result['ms']);
    debug['hostInspectorId'] = id;
    debug['arkWebId'] = String(binding.webId);
    node.webviewDebug = debug;
    return [node];
  }

  static domEvidence(id: string, host: RectPayload, density: number, context?: UIContext): Record<string, Object> | undefined {
    if (!ArkWebCollector.enabled) return undefined;
    const binding = ArkWebCollector.bindings.get(id);
    const raw = binding?.result?.['paintScene'] as Record<string, Object> | undefined;
    if (!binding || !raw || density <= 0) return undefined;
    const scene = JSON.parse(JSON.stringify(raw)) as Record<string, Object>;
    scene['semanticOidBase'] = binding.base;
    const documents = scene['documents'] as Record<string, Object>[];
    const viewport = documents[0]?.['viewport'] as Record<string, Object> | undefined;
    const dpr = Number(viewport?.['dpr']);
    const k = dpr / density;
    // Inspector bounds alone do not reveal native host transforms. Keep the
    // intended viewport map as an observation gap until ArkUI facts prove it.
    const mapping = arkWebHostMapping(context, id, host, density, k);
    scene['localToScreen'] = mapping;
    if (!Number.isFinite(k) || k <= 0 || Math.abs(Number(viewport?.['w']) * k - host.width) > 1) {
      const mismatch: Record<string, Object> = {};
      mismatch['state'] = 'unknown'; mismatch['reason'] = 'dom-host-viewport-mismatch';
      scene['localToScreen'] = mismatch;
    }
    const evidence: Record<string, Object> = {};
    evidence['state'] = 'known'; evidence['value'] = scene;
    return evidence;
  }

  private static convert(raw: Record<string, Object>, host: RectPayload, k: number, base: number, depth: number): DisplayItem | null {
    if (depth > 48) return null;
    const id = Number(raw['id']);
    const x = Number(raw['x']), y = Number(raw['y']), w = Number(raw['w']), h = Number(raw['h']);
    if (!Number.isInteger(id) || id < 1 || id >= 65536 || ![x, y, w, h].every((n: number) => Number.isFinite(n))) return null;
    const frame: RectPayload = { x: host.x + x * k, y: host.y + y * k, width: w * k, height: h * k };
    const bounds: RectPayload = { x: 0, y: 0, width: w * k, height: h * k };
    const children: DisplayItem[] = [];
    const rawChildren = raw['children'] as Record<string, Object>[] | undefined;
    if (rawChildren) for (const child of rawChildren) {
      const item = ArkWebCollector.convert(child, host, k, base, depth + 1);
      if (item) children.push(item);
    }
    const node: DisplayItem = { cls: String(raw['tag']), oid: base + id, frame: frame, bounds: bounds,
      alpha: raw['op'] === undefined ? 1 : Number(raw['op']), isHidden: raw['visibility'] === 'hidden' || raw['visibility'] === 'collapse', visibilityScope: 'self', source: 'webview', virtual: true, subitems: children };
    if (typeof raw['domId'] === 'string') node.accessibilityIdentifier = raw['domId'] as string;
    if (typeof raw['aria'] === 'string') node.accessibilityLabel = raw['aria'] as string;
    if (typeof raw['text'] === 'string') node.text = raw['text'] as string;
    if (typeof raw['val'] === 'string') node.value = raw['val'] as string;
    if (typeof raw['ph'] === 'string') node.placeholder = raw['ph'] as string;
    if (typeof raw['bg'] === 'string') node.backgroundColor = raw['bg'] as string;
    if (typeof raw['clickable'] === 'boolean') node.click = raw['clickable'] as boolean;
    if (typeof raw['en'] === 'boolean') node.enabled = raw['en'] as boolean;
    if (typeof raw['foc'] === 'boolean') node.focused = raw['foc'] as boolean;
    if (typeof raw['focusable'] === 'boolean') node.focusable = raw['focusable'] as boolean;
    if (typeof raw['editable'] === 'boolean') node.editable = raw['editable'] as boolean;
    // planning/314 §3.5 —— 以下四项 walk.js 一直在发，这里此前没搬，于是同一个网页在
    // Android WebView 与鸿蒙 ArkWeb 上得到的 ViewState 不同（Android 搬 11 个、这里只有 5 个）。
    if (typeof raw['lclick'] === 'boolean') node.longClick = raw['lclick'] as boolean;
    if (typeof raw['sel'] === 'boolean') node.selected = raw['sel'] as boolean;
    if (typeof raw['scrollable'] === 'boolean') node.scrollable = raw['scrollable'] as boolean;
    if (typeof raw['sd'] === 'string') node.scrollDirection = raw['sd'] as string;
    if (typeof raw['clip'] === 'boolean') node.clipsToBounds = raw['clip'] as boolean;
    const debug: Record<string, string> = {};
    const fields: string[][] = [['path', 'domPath'], ['tid', 'testId'], ['shadow', 'openShadowRoot'],
      ['faccess', 'frameAccess'], ['geometrySource', 'geometrySource'], ['pe', 'pointerEvents'], ['pos', 'position'], ['zi', 'zIndex']];
    for (const field of fields) {
      if (raw[field[0]] !== undefined && raw[field[0]] !== null) debug[field[1]] = String(raw[field[0]]);
    }
    node.webviewDebug = debug;
    return node;
  }
}
