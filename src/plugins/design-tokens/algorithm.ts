/**
 * planning/315 §4.9 —— 设计 Token 的通用契约与匹配器。
 *
 * core 只认形状、不认业务语义（D46）：token 名、轴名与取值都是插件 catalog 给的不透明字符串，
 * core 不知道哪条轴是深浅、哪个版式叫 Kuflix。匹配器是纯函数，web、server、CLI 共用（D35 / D43）。
 *
 * 结论的来源分三档（D34）：`runtime` = App 经 associatedData 上报的绑定（●），`static` = 构建期映射（◐），
 * `value` = 同类型、按模式取值相等（○）。值匹配永远只是候选，不渲染成绑定。
 */
import type { AssociatedDataCategory, Snapshot, ViewNode } from '../../contracts/visual/types.js';

// ───────────────────────── 契约（§4.9.2） ─────────────────────────

export type DesignTokenType = 'color' | 'fontSize' | 'fontWeight' | 'lineHeight' | 'spacing' | 'radius' | 'size' | 'opacity';

export type DesignTokenFieldPath =
  | 'textStyle.textColor' | 'textStyle.fontSize' | 'textStyle.fontWeight' | 'textStyle.lineHeight'
  | 'style.backgroundColor' | 'style.cornerRadius' | 'style.border.color' | 'style.border.width'
  | 'style.opacity' | 'image.tintColor' | `box.${'top' | 'right' | 'bottom' | 'left' | 'gap'}`
  | `style.gradient.${number}`;

export interface DesignTokenValue {
  /** 缺的轴 = 对该轴所有取值成立；`{}` 是兜底层，只在没有更具体的取值时用。 */
  when: Record<string, string>;
  /** 宽度阶梯：同一 `when` 下取 ≤ 当前窗口宽的最大档；缺省即基础档。 */
  minWidthDp?: number;
  value: string | number;
}

export interface DesignToken {
  name: string;
  type: DesignTokenType;
  /** 排序：语义优先。 */
  tier?: 'semantic' | 'primitive';
  aliasOf?: string;
  /** 同一 token 的其它写法（D43）：● 绑定先按 name 找，找不到再按别名找。 */
  aliases?: string[];
  appliesTo?: DesignTokenFieldPath[];
  /** 构建期静态扫描的用量，只用来给候选排序。 */
  usage?: { total: number; byField?: Partial<Record<DesignTokenFieldPath, number>> };
  /**
   * 同一模式可以有多条取值，任一相等即算这个 token（同一 token 有两条渲染路径时，
   * 例如 Android 走 token 表与走资源，§10.13）。
   */
  values: DesignTokenValue[];
  code?: Partial<Record<'uikit' | 'swiftui' | 'android-xml' | 'compose' | 'arkts', string>>;
  description?: string;
  docUrl?: string;
  deprecated?: boolean;
}

export interface DesignTokenCatalog {
  id: string;
  version: string;
  platform?: string;
  /** 轴由 catalog 声明，core 只当不透明字符串。 */
  modes: Record<string, string[]>;
  /** 界面上的模式名（D46）；缺省显示原值。 */
  modeLabels?: Record<string, Record<string, string>>;
  tokens: DesignToken[];
}

/** 插件 manifest 的 `contributes.designTokens`：值都是本插件 `actions` 里声明过的 action id。 */
export interface PluginDesignTokensContribution {
  /**
   * 入参 `{ platform, bundleId?, appVersion?, buildId?, catalogVersion? }`，返回
   * `{ catalog: DesignTokenCatalog | null, versions?: DesignTokenCatalogVersion[] }`。
   * 插件可以给一端备几份 catalog：`catalogVersion` 缺省时给默认那份，给了就给那一份（认 `version` 或 `label`），
   * 没有这一份回 `catalog: null`；`versions` 列出本端全部，web 据此给出切换。
   */
  catalog: string;
  /** 可选：入参同上加 `snapshotId`，返回 `{ mode: Record<string, string> | null }`。 */
  context?: string;
  /**
   * 可选：源码里的静态引用（◐）。入参同 context 再加 `classNames`（快照里出现过的类名），返回
   * `{ references: Record<类名, token 名[]> }`：这个类在源码里引用过的 token。core 用节点自己与祖先的类引用过的
   * token 收窄值匹配（离节点最近的类的引用为准）。`catalogVersion` 是这次实际用的 catalog 的 `version`。
   * 还可以回 `facts: DesignTokenFact[]`（调用点事实，比源码引用强）、`factsSource`（事实从哪来）、
   * `pending: true`（这个包的事实还在准备，core 不缓存这次结果）。入参的 `buildId` 是快照 `app.buildId`。
   */
  annotate?: string;
}

/** 插件给一端备的一份 catalog。 */
export interface DesignTokenCatalogVersion {
  /** 与那份 catalog 的 `version` 相同，请求时用它（或 `label`）选。 */
  version: string;
  /** 给人看的短名（如 `android_20261014`）；缺省显示 `version`。 */
  label?: string;
  /** 不指定时用的那份。 */
  default?: boolean;
}

/** 一个节点上可匹配的模式：catalog 的轴（不透明字符串）+ 量到的窗口宽。 */
export interface DesignMode {
  axes: Record<string, string>;
  windowWidthDp?: number;
}

/**
 * `hardcoded`（D49）：代码把这个句柄的这个属性设成了写死的值，且实际值就是它——调用点事实里有这个写死值，
 * 却没有哪个同句柄的 token 在本模式下取值等于实际值。App 上报的 `literal` 只是提示（D47），这一条有代码为证。
 */
export type TokenFindingStatus = 'match' | 'mismatch' | 'ambiguous' | 'offPalette' | 'undefinedInMode' | 'hardcoded';
export type TokenProvenance = 'runtime' | 'static' | 'value';
/**
 * 结论的附加原因：
 * - `otherMode`：节点自己的模式里对不上，另一模式的取值对上了（D45，记 ○ 不判 ✕）；
 * - `otherWidthTier`：同一组条件下别的宽度档对上了（容器按自己的宽度查 token）；
 * - `fallbackLayer`：用了兜底层 `when: {}`；
 * - `notInCatalog`：绑定的名字在 catalog 里找不到（catalog 缺一条，不丢弃这条绑定）。
 */
export type TokenFindingReason = 'otherMode' | 'otherWidthTier' | 'fallbackLayer' | 'notInCatalog';

export interface TokenCandidate {
  token: string;
  /** 这条候选为什么排在这里：`appliesTo` / `usage` / `semantic` / `value`。 */
  why: string;
  /** 这个 token 用在本字段上的静态用量（catalog `usage.byField`），没有就省略。面板据此说明排序。 */
  usage?: number;
}

/**
 * ◐ 定下来靠的是什么，从强到弱：
 * - `code`：调用点事实——节点所在的那个句柄（宿主类的字段 / view id / 宿主自己）的这个属性，在代码里设成过它；
 * - `class`：节点自己的类在源码里引用过它（同值的 token 里只有它）；
 * - `ancestor`：只有祖先的类引用过它。祖先给别的子 View、别的状态用的 token 也算进来，所以只是「可能」，
 *   不计入确定（覆盖率另记 `likely`）。
 */
export interface TokenStaticBasis {
  kind: 'code' | 'class' | 'ancestor';
  /** code：`宿主.字段` / `宿主#id` / `宿主`（自己）；class / ancestor：那个类。 */
  source: string;
  /** ancestor：离节点几层。 */
  distance?: number;
}

/**
 * 调用点事实（插件 `annotate` 给）：宿主类的某个句柄的某个属性，在代码里设成过这些 token。
 * 句柄与快照对得上：节点的 `debug.ivarTraces`（宿主类 + 字段名）、`debug.resourceId`（Android view id）、
 * 节点自己的类（`self`）。匹配使用完整运行时身份，简名只用于展示。
 */
export interface DesignTokenFact {
  host: string;
  /** 缺少完整身份时，展示名相等不能证明调用点归属。 */
  qhost?: string;
  /** 宿主类的字段 / 属性名；ObjC 不带前导下划线。 */
  ivar?: string;
  /** Android view id 名（`R.id.title` 的 `title`）。 */
  id?: string;
  /** 设在宿主自己身上（`self.backgroundColor = …`）。 */
  self?: boolean;
  field: DesignTokenFieldPath;
  tokens: string[];
  /**
   * 同一处代码设成过的写死值（D49）：颜色 `#AARRGGBB`，数值按 pt。`[UIColor whiteColor]`、`colorWithRed:…` 的常量、
   * `colorWithHexRGB:@"…"`、`systemFontOfSize:14`、`cornerRadius = 4` 这类。与 `tokens` 可以同时有（分支里一边 token
   * 一边写死）。
   */
  literals?: Array<string | number>;
}

export interface TokenFinding {
  field: DesignTokenFieldPath;
  actual: string | number;
  status: TokenFindingStatus;
  provenance: TokenProvenance;
  /** 绑定的 token；值匹配时是排第一的候选（D43）。 */
  token?: string;
  /** 值匹配时 `token` 为什么排第一、它在本字段上的用量（与 `candidates` 里每条的含义相同）。 */
  why?: string;
  usage?: number;
  expected?: string | number;
  candidates?: TokenCandidate[];
  nearest?: { token: string; delta: string };
  reason?: TokenFindingReason;
  /** `reason: 'otherMode'` 时，对上的那条取值的条件。 */
  matchedWhen?: Record<string, string>;
  /** 判断用到了未知的轴（模式没报），结论可信度低。 */
  lowConfidence?: boolean;
  /** 绑定声明的派生透明度（App 报「token X 再乘 alpha」，如 `colorWithAlphaComponent:`），0–1。 */
  alpha?: number;
  /** 绑定声明的强制模式（App 报「token X 取的是深色那一份」，如 iOS `ykn_x.dark`），盖在节点模式上算期望值。 */
  forcedMode?: Record<string, string>;
  /** ◐ 的依据（provenance `static` 时有）。 */
  staticBasis?: TokenStaticBasis;
  /** `hardcoded` 的依据：写死这个值的那一处（`宿主.字段` / `宿主#id` / `宿主`）。 */
  literalBasis?: { source: string };
  /**
   * App 报这个值不是从 token 取的（绑定 `{ "literal": true }`）。只是提示，不进结论（D47）：App 只知道值出自
   * `colorWithRed:` / `systemFontOfSize:` 这类工厂，UIKit 自己转一手的颜色、拿 token 字号配别的字体也走这些工厂
   * （§10.17 审计）。结论照没有绑定时算（○ / 不在色板），源码引用也不把它定成 ◐；面板不显示。
   */
  literal?: boolean;
}

export interface NodeTokenFindings {
  runtimeId: string;
  stablePath: string;
  className: string;
  mode: DesignMode;
  findings: TokenFinding[];
}

export interface TokenCoverageCounts {
  /** 分母：有值、且 catalog 里有对应类型的属性行。 */
  rows: number;
  /** 带 token 名：match / mismatch / ambiguous。 */
  tagged: number;
  /** ● / ◐ 且 match。 */
  certain: number;
  /** 值在色板内：match / ambiguous（含其它模式命中）。 */
  inPalette: number;
}

export interface TokenCoverage extends TokenCoverageCounts {
  byStatus: Record<TokenFindingStatus, number>;
  byProvenance: Record<TokenProvenance, number>;
  byReason: Partial<Record<TokenFindingReason, number>>;
  byField: Partial<Record<DesignTokenFieldPath, TokenCoverageCounts>>;
  lowConfidence: number;
  /** App 报「不是从 token 取的」的行（`literal` 提示，已按值匹配算进上面各项）。 */
  literal: number;
  /** 只靠祖先的类引用定下的 ◐（`staticBasis.kind === 'ancestor'`）：可能，不计入 `certain`。 */
  likely: number;
  /** 有值、但 catalog 里没有这类 token 的行（不进分母）。 */
  skippedRows: number;
}

/** 节点上的绑定与模式上报名（D34 / §4.9.2）：任何 App 都能报，内容由 App 定。 */
export const DESIGN_TOKENS_ASSOCIATED_DATA = 'facet.design-tokens';
export const DESIGN_MODE_ASSOCIATED_DATA = 'facet.design-mode';
/**
 * App 侧设计 Token 记录的完整度（planning 315 §10.24），报在 key window 的根上，与 `coowise.design-mode` 同处。
 * 记录要在设计模式开着时才装：开之前建好的 View、启动时取好的字体认不出，绑定就少一截。
 */
export const DESIGN_RECORDING_ASSOCIATED_DATA = 'facet.design-recording';

/**
 * - `complete`：从 App 启动就在记（上次开过设计模式，这次启动时就装上了）；
 * - `partial`：启动后才开始记，之前建好的 View / 取好的值认不出，重启 App 可补全；
 * - `off`：没在记（设计模式没开）。
 */
export type DesignTokenRecordingState = 'complete' | 'partial' | 'off';

export interface DesignTokenRecording {
  state: DesignTokenRecordingState;
  /** `partial` 时：启动后多久开始记的（毫秒）。 */
  startedAfterLaunchMs?: number;
  /** 记不全的别的原因，App 自己的话（如 release 包里类被混淆、还没拿到改名表），原样给人看。 */
  notes?: string[];
}

const FIELD_TYPES: Record<string, DesignTokenType> = {
  'textStyle.textColor': 'color',
  'textStyle.fontSize': 'fontSize',
  'textStyle.fontWeight': 'fontWeight',
  'textStyle.lineHeight': 'lineHeight',
  'style.backgroundColor': 'color',
  'style.cornerRadius': 'radius',
  'style.border.color': 'color',
  'style.border.width': 'size',
  'style.opacity': 'opacity',
  'image.tintColor': 'color',
};

export function tokenTypeForField(field: DesignTokenFieldPath): DesignTokenType {
  if (field.startsWith('style.gradient.')) return 'color';
  if (field.startsWith('box.')) return 'spacing';
  return FIELD_TYPES[field] ?? 'spacing';
}

// ───────────────────────── 值的归一与距离 ─────────────────────────

/** 长度 / 字号的容差：px↔dp 取整（§4.9.3）。 */
export const TOKEN_LENGTH_TOLERANCE = 0.5;

/**
 * 颜色统一成大写 `#AARRGGBB`。8 位十六进制按 `#AARRGGBB` 读（Android / 鸿蒙与 web 的 `parseColorString`
 * 同口径）；数组按 RGBA，通道 ≤ 1 视为 0–1。认不出的返回 undefined。
 */
export function normalizeTokenColor(value: unknown): string | undefined {
  const hex2 = (n: number): string => Math.round(Math.min(255, Math.max(0, n))).toString(16).padStart(2, '0').toUpperCase();
  if (Array.isArray(value) && value.length >= 3 && value.every((v) => typeof v === 'number')) {
    const [r, g, b, a = 1] = value as number[];
    const scale = Math.max(r!, g!, b!) <= 1 ? 255 : 1;
    const alpha = a <= 1 ? a * 255 : a;
    return `#${hex2(alpha)}${hex2(r! * scale)}${hex2(g! * scale)}${hex2(b! * scale)}`;
  }
  if (typeof value !== 'string') return undefined;
  const s = value.trim();
  const hex = /^#([0-9a-f]{3,8})$/i.exec(s);
  if (hex) {
    let h = hex[1]!.toUpperCase();
    if (h.length === 3) h = `F${h}`;
    if (h.length === 4) h = h.split('').map((c) => c + c).join('');
    if (h.length === 6) h = `FF${h}`;
    return h.length === 8 ? `#${h}` : undefined;
  }
  const fn = /^rgba?\(\s*([\d.]+)[\s,]+([\d.]+)[\s,]+([\d.]+)(?:[\s,/]+([\d.]+%?))?\s*\)$/i.exec(s);
  if (fn) {
    const a = fn[4] === undefined ? 1 : fn[4].endsWith('%') ? Number(fn[4].slice(0, -1)) / 100 : Number(fn[4]);
    return `#${hex2(a * 255)}${hex2(Number(fn[1]))}${hex2(Number(fn[2]))}${hex2(Number(fn[3]))}`;
  }
  return undefined;
}

function toLab(argb: string): [number, number, number, number] {
  const n = (i: number): number => Number.parseInt(argb.slice(i, i + 2), 16);
  const lin = (c: number): number => { const v = c / 255; return v <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4; };
  const [r, g, b] = [lin(n(3)), lin(n(5)), lin(n(7))];
  const x = (r * 0.4124 + g * 0.3576 + b * 0.1805) / 0.95047;
  const y = r * 0.2126 + g * 0.7152 + b * 0.0722;
  const z = (r * 0.0193 + g * 0.1192 + b * 0.9505) / 1.08883;
  const f = (t: number): number => (t > 0.008856 ? Math.cbrt(t) : 7.787 * t + 16 / 116);
  return [116 * f(y) - 16, 500 * (f(x) - f(y)), 200 * (f(y) - f(z)), n(1) / 255];
}

/** CIE76 ΔE，透明度差按 100 倍计入（半透明与不透明同色不能算近）。 */
export function colorDeltaE(a: string, b: string): number {
  const [l1, a1, b1, al1] = toLab(a);
  const [l2, a2, b2, al2] = toLab(b);
  return Math.hypot(l1 - l2, a1 - a2, b1 - b2, (al1 - al2) * 100);
}

function valuesEqual(type: DesignTokenType, actual: string | number, expected: string | number): boolean {
  if (type === 'color') return typeof actual === 'string' && normalizeTokenColor(expected) === actual;
  return typeof actual === 'number' && typeof expected === 'number' && Math.abs(actual - expected) <= TOKEN_LENGTH_TOLERANCE;
}

function distance(type: DesignTokenType, actual: string | number, expected: string | number): number {
  if (type === 'color') {
    const e = normalizeTokenColor(expected);
    return typeof actual === 'string' && e ? colorDeltaE(actual, e) : Number.POSITIVE_INFINITY;
  }
  return typeof actual === 'number' && typeof expected === 'number' ? Math.abs(actual - expected) : Number.POSITIVE_INFINITY;
}

/**
 * 只差透明度的颜色写「RGB 相同 · 透明度 X%」（X 是 token 的）：ΔE 把透明度折进去之后看不出 RGB 就在色板里
 * （2026-10-21：90% 的黑写成「ΔE 10.2」，色板里的黑只有 5 / 10 / 30 / 40 / 60 / 70 / 100%）。
 */
function formatDelta(type: DesignTokenType, d: number, actual: string | number, expected: string | number): string {
  if (type !== 'color') return `差 ${d.toFixed(1)}`;
  const e = normalizeTokenColor(expected);
  if (typeof actual === 'string' && e && actual.slice(3) === e.slice(3)) {
    return `RGB 相同 · 透明度 ${Math.round((Number.parseInt(e.slice(1, 3), 16) / 255) * 100)}%`;
  }
  return `ΔE ${d.toFixed(1)}`;
}

// ───────────────────────── 取字段 ─────────────────────────

export interface TokenFieldValue {
  field: DesignTokenFieldPath;
  value: string | number;
}

const isNum = (v: unknown): v is number => typeof v === 'number' && Number.isFinite(v);

/**
 * 从节点取出可匹配的属性值。没意义的值不出行：全透明背景、0 圆角、不透明度 1、没有文字的文字样式。
 * `style` 缺时从 `paintEvidence` 补（D43）：四角相同的半径当圆角，实色填充当背景，渐变每个色标各算一行。
 * 自绘 View 画的位图（SDK 的 `_DrawBitmap`，`debug.source: customdraw`）不取背景：那是图片的采样色，供画布画占位块，
 * 不是谁选的颜色。2026-10-21 MI 8 优酷剧集详情页 695 行里有 86 行是它，85 行被判成「不在色板」。
 */
export function extractTokenFields(node: ViewNode): TokenFieldValue[] {
  const out: TokenFieldValue[] = [];
  const push = (field: DesignTokenFieldPath, value: string | number | undefined): void => {
    if (value !== undefined) out.push({ field, value });
  };
  const color = (v: unknown): string | undefined => {
    const c = normalizeTokenColor(v);
    return c && !c.startsWith('#00') ? c : undefined;
  };
  const ts = node.textStyle;
  if (ts && typeof node.text === 'string' && node.text.trim()) {
    push('textStyle.textColor', color(ts.textColor));
    if (isNum(ts.fontSize) && ts.fontSize > 0) push('textStyle.fontSize', ts.fontSize);
    const weight = Number(ts.fontWeight);
    if (ts.fontWeight !== undefined && Number.isFinite(weight)) push('textStyle.fontWeight', weight);
    if (isNum(ts.lineHeight) && ts.lineHeight > 0) push('textStyle.lineHeight', ts.lineHeight);
  }
  const st = node.style ?? {};
  const sampledBitmap = node.className === '_DrawBitmap' && node.debug?.source === 'customdraw';
  let background = sampledBitmap ? undefined : color(st.backgroundColor);
  let radius = isNum(st.cornerRadius) && st.cornerRadius > 0 ? st.cornerRadius : undefined;
  const fills = node.paintEvidence?.background;
  if (fills && fills.state !== 'unknown') {
    let gradientIndex = 0;
    for (const fill of fills.value) {
      // 色标全同色的渐变画出来就是纯色：GaiaX 把 background-color 画成两个同色色标的 GradientDrawable，按背景色算
      const stops = fill.colors.map((c) => normalizeTokenColor(c));
      if (fill.kind === 'solid' || (stops.length > 0 && stops[0] !== undefined && stops.every((c) => c === stops[0]))) {
        if (!background && !sampledBitmap) background = color(fill.colors[0]);
      } else {
        for (const c of fill.colors) push(`style.gradient.${gradientIndex++}`, color(c));
      }
      if (radius === undefined && fill.radii.every((r) => r === fill.radii[0]) && fill.radii[0] > 0) radius = fill.radii[0];
    }
  }
  push('style.backgroundColor', background);
  push('style.cornerRadius', radius);
  if (st.border && isNum(st.border.width) && st.border.width > 0) {
    push('style.border.width', st.border.width);
    push('style.border.color', color(st.border.color));
  }
  if (isNum(st.opacity) && st.opacity < 1 && st.opacity > 0) push('style.opacity', st.opacity);
  if (node.kindData?.kind === 'image') push('image.tintColor', color(node.kindData.tintColor));
  return out;
}

// ───────────────────────── 模式（D45） ─────────────────────────

function categoryFields(cat: AssociatedDataCategory, shared?: Snapshot['sharedAssociatedData']): Record<string, unknown> | undefined {
  if (cat.fields) return cat.fields;
  return cat.ref ? shared?.[cat.ref] : undefined;
}

function findCategory(node: ViewNode, name: string, shared?: Snapshot['sharedAssociatedData']): Record<string, unknown> | undefined {
  const cat = node.associatedData?.find((c) => c.name === name);
  return cat ? categoryFields(cat, shared) : undefined;
}

/** App 窗口的逻辑宽度（dp / pt），量不到返回 undefined。取 key window，没有就取根节点。 */
export function snapshotWindowWidthDp(snapshot: Snapshot): number | undefined {
  const key = snapshot.windows?.find((w) => w.isKeyWindow) ?? snapshot.windows?.[0];
  const w = key?.frame.w ?? snapshot.rootView?.frame.w;
  if (!isNum(w) || w <= 0) return undefined;
  const unit = snapshot.metadata?.coordinateUnit;
  if (unit === 'physicalPx') {
    const scale = snapshot.metadata?.screenScale;
    return isNum(scale) && scale > 0 ? w / scale : undefined;
  }
  return w;
}

function readModeReport(fields: Record<string, unknown> | undefined): Partial<DesignMode> | undefined {
  if (!fields) return undefined;
  const axes: Record<string, string> = {};
  let windowWidthDp: number | undefined;
  for (const [k, v] of Object.entries(fields)) {
    if (k === 'windowWidthDp') { if (isNum(v)) windowWidthDp = v; continue; }
    if (typeof v === 'string' && v) axes[k] = v;
  }
  return { axes, ...(windowWidthDp !== undefined ? { windowWidthDp } : {}) };
}

function readRecordingReport(fields: Record<string, unknown> | undefined): DesignTokenRecording | undefined {
  const state = fields?.state;
  if (state !== 'complete' && state !== 'partial' && state !== 'off') return undefined;
  const after = fields?.startedAfterLaunchMs;
  const notes = Array.isArray(fields?.notes)
    ? fields.notes.filter((n): n is string => typeof n === 'string' && n.trim().length > 0).slice(0, 5).map((n) => n.slice(0, 500))
    : [];
  return {
    state,
    ...(isNum(after) && after >= 0 ? { startedAfterLaunchMs: Math.round(after) } : {}),
    ...(notes.length ? { notes } : {}),
  };
}

/**
 * 快照里 App 报的记录完整度（`coowise.design-recording`）：key window 的根上那份，没有就取树上第一个。
 * 给插件面板等不跑匹配的地方用；跑匹配时 [matchSnapshotTokens] 顺带给出同一份。
 */
export function snapshotDesignRecording(snapshot: Snapshot): DesignTokenRecording | undefined {
  const keyRoot = snapshot.windows?.find((w) => w.isKeyWindow)?.rootRuntimeId;
  const shared = snapshot.sharedAssociatedData;
  let first: DesignTokenRecording | undefined;
  const stack: ViewNode[] = snapshot.rootView ? [snapshot.rootView] : [];
  while (stack.length) {
    const node = stack.pop()!;
    const report = readRecordingReport(findCategory(node, DESIGN_RECORDING_ASSOCIATED_DATA, shared));
    if (report) {
      if (keyRoot === undefined || node.identity.runtimeId === keyRoot) return report;
      first ??= report;
    }
    const children = node.children ?? [];
    for (let i = children.length - 1; i >= 0; i--) stack.push(children[i]!);
  }
  return first;
}

function mergeMode(base: DesignMode, report: Partial<DesignMode> | undefined): DesignMode {
  if (!report) return base;
  return {
    axes: { ...base.axes, ...report.axes },
    ...(report.windowWidthDp !== undefined ? { windowWidthDp: report.windowWidthDp } : base.windowWidthDp !== undefined ? { windowWidthDp: base.windowWidthDp } : {}),
  };
}

// ───────────────────────── catalog 索引与取值 ─────────────────────────

export interface CatalogIndex {
  catalog: DesignTokenCatalog;
  byName: Map<string, DesignToken>;
  byType: Map<DesignTokenType, DesignToken[]>;
}

/** 同一个 catalog 对象只建一次索引（core 按插件提交缓存 catalog，值匹配的缓存挂在索引上，跨请求复用）。catalog 建索引后不要再改。 */
const catalogIndexes = new WeakMap<DesignTokenCatalog, CatalogIndex>();

export function indexCatalog(catalog: DesignTokenCatalog): CatalogIndex {
  let index = catalogIndexes.get(catalog);
  if (!index) catalogIndexes.set(catalog, (index = buildCatalogIndex(catalog)));
  return index;
}

function buildCatalogIndex(catalog: DesignTokenCatalog): CatalogIndex {
  const byName = new Map<string, DesignToken>();
  const byType = new Map<DesignTokenType, DesignToken[]>();
  for (const t of catalog.tokens) {
    byName.set(t.name, t);
    const list = byType.get(t.type) ?? [];
    list.push(t);
    byType.set(t.type, list);
  }
  for (const t of catalog.tokens) for (const a of t.aliases ?? []) if (!byName.has(a)) byName.set(a, t);
  return { catalog, byName, byType };
}

interface ModeValues {
  values: Array<string | number>;
  lowConfidence: boolean;
  fallback: boolean;
}

function whenApplies(when: Record<string, string>, axes: Record<string, string>): { ok: boolean; wildcard: boolean } {
  let wildcard = false;
  for (const [axis, val] of Object.entries(when)) {
    const have = axes[axis];
    if (have === undefined) { wildcard = true; continue; }
    if (have !== val) return { ok: false, wildcard };
  }
  return { ok: true, wildcard };
}

/**
 * 模式的键：轴按名排序 + 窗口宽。按对象记住（子树没上报模式时节点沿用父节点的那个对象），
 * 一张快照里通常只有一两个不同的键。
 */
const modeKeys = new WeakMap<DesignMode, string>();
function modeKey(mode: DesignMode): string {
  let key = modeKeys.get(mode);
  if (key === undefined) {
    key = `${Object.keys(mode.axes).sort().map((axis) => `${axis}=${mode.axes[axis]}`).join('&')}|${mode.windowWidthDp ?? ''}`;
    modeKeys.set(mode, key);
  }
  return key;
}

/**
 * token → 模式键 → 本模式取值。按 token 对象记：catalog 在 core 里按插件提交缓存，同一份 catalog 的 token 对象
 * 跨请求复用。原先每个节点的每个字段都把本端几百个 token 的取值重算一遍（分组时还 JSON.stringify），
 * 占匹配耗时的三分之二（Benchmarks snapshot-design-tokens 基线 2026-10-21）。
 */
const modeValuesCache = new WeakMap<DesignToken, Map<string, ModeValues>>();

/** 一个 token 在某模式下的合法取值：同一 `when` 取 ≤ 窗口宽的最大档；更具体的组都不适用时才用兜底层。返回的数组只读。 */
export function tokenValuesInMode(token: DesignToken, mode: DesignMode): ModeValues {
  const key = modeKey(mode);
  let byMode = modeValuesCache.get(token);
  if (!byMode) modeValuesCache.set(token, (byMode = new Map()));
  let hit = byMode.get(key);
  if (!hit) {
    hit = computeTokenValuesInMode(token, mode);
    Object.freeze(hit.values);
    byMode.set(key, hit);
  }
  return hit;
}

function computeTokenValuesInMode(token: DesignToken, mode: DesignMode): ModeValues {
  const groups = new Map<string, DesignTokenValue[]>();
  for (const v of token.values) {
    const key = JSON.stringify(Object.entries(v.when).sort(([a], [b]) => a.localeCompare(b)));
    const list = groups.get(key) ?? [];
    list.push(v);
    groups.set(key, list);
  }
  const width = mode.windowWidthDp;
  const pick = (list: DesignTokenValue[]): DesignTokenValue[] => {
    const tiers = list.map((v) => v.minWidthDp ?? 0).filter((t) => (width === undefined ? t === 0 : t <= width));
    if (!tiers.length) return [];
    const best = Math.max(...tiers);
    return list.filter((v) => (v.minWidthDp ?? 0) === best);
  };
  const values: Array<string | number> = [];
  let lowConfidence = false;
  let fallbackList: DesignTokenValue[] | undefined;
  for (const list of groups.values()) {
    const when = list[0]!.when;
    if (Object.keys(when).length === 0) { fallbackList = list; continue; }
    const { ok, wildcard } = whenApplies(when, mode.axes);
    if (!ok) continue;
    const picked = pick(list);
    if (picked.length && wildcard) lowConfidence = true;
    values.push(...picked.map((v) => v.value));
  }
  if (values.length === 0 && fallbackList) {
    return { values: pick(fallbackList).map((v) => v.value), lowConfidence, fallback: true };
  }
  return { values, lowConfidence, fallback: false };
}

// ───────────────────────── 匹配（§4.9.3） ─────────────────────────

/**
 * 同值候选的排序：`appliesTo` 命中 › 层级（语义 › 未标 › 基础色）› 本字段用量 › 总用量。
 * 层级排在用量前面（用户 2026-10-21）：基础色 `co_7`、`cw_1` 这类短名字在业务代码里用得多，
 * 按用量排会压在 `ykn_primaryUnselected` 这类语义名前面，而设计稿上写的是语义名。
 */
function rankKey(token: DesignToken, field: DesignTokenFieldPath): Array<number | string> {
  return [
    token.appliesTo ? (token.appliesTo.includes(field) ? 0 : 2) : 1,
    token.tier === 'semantic' ? 0 : token.tier === 'primitive' ? 2 : 1,
    -(token.usage?.byField?.[field] ?? 0),
    -(token.usage?.total ?? 0),
    token.deprecated ? 1 : 0,
    token.name,
  ];
}

/**
 * 排序里依据挪不动的两档：`appliesTo` 命中与层级。源码引用、调用点事实只在同一档里往前挪——
 * 祖先类引用过的 `cv_4`、`cb_8` 不能压到 `ykn_vipPrimaryInfo` 前面（用户 2026-10-21）。
 */
function rankBand(token: DesignToken, field: DesignTokenFieldPath): number {
  const [applies, tier] = rankKey(token, field) as [number, number];
  return applies * 3 + tier;
}

function compareRank(a: Array<number | string>, b: Array<number | string>): number {
  for (let i = 0; i < a.length; i++) {
    const x = a[i]!;
    const y = b[i]!;
    if (x === y) continue;
    return typeof x === 'number' && typeof y === 'number' ? x - y : String(x).localeCompare(String(y));
  }
  return 0;
}

function whyRanked(token: DesignToken, field: DesignTokenFieldPath): string {
  if (token.appliesTo?.includes(field)) return 'appliesTo';
  if (token.tier === 'semantic') return 'semantic';
  if (token.usage?.byField?.[field]) return 'usage';
  return 'value';
}

function candidateOf(token: DesignToken, field: DesignTokenFieldPath): TokenCandidate {
  const usage = token.usage?.byField?.[field];
  return { token: token.name, why: whyRanked(token, field), ...(usage ? { usage } : {}) };
}

/** 值匹配的排序结果：第一条写进 `token` / `why` / `usage`，其余进 `candidates`。 */
function rankedFields(ranked: DesignToken[], field: DesignTokenFieldPath): Pick<TokenFinding, 'token' | 'why' | 'usage' | 'candidates'> {
  const { token, why, usage } = candidateOf(ranked[0]!, field);
  return {
    token, why, ...(usage ? { usage } : {}),
    ...(ranked.length > 1 ? { candidates: ranked.slice(1).map((t) => candidateOf(t, field)) } : {}),
  };
}

function rankTokens(tokens: DesignToken[], field: DesignTokenFieldPath): DesignToken[] {
  return [...tokens].sort((a, b) => compareRank(rankKey(a, field), rankKey(b, field)));
}

interface BindingRef {
  /** `literal` 时为空。 */
  token: string;
  provenance: TokenProvenance;
  /**
   * 软绑定：App 只知道「这个属性引用了名为 X 的资源」，不知道 X 算不算设计 token
   * （例如 inflate 时记下的 `@color/…`，业务模块自己的颜色也在里面）。catalog 里没有 X 时当作没有绑定，
   * 退回值匹配，而不是报「catalog 里没有 X」。
   */
  soft?: boolean;
  /**
   * 派生透明度：App 只知道「这是 token X 再设了透明度 a」（iOS `colorWithAlphaComponent:`、Android
   * `ColorUtils.setAlphaComponent`）。只对颜色有意义：期望值换成 X 的取值、透明度换成 a 再比。
   */
  alpha?: number;
  /**
   * 强制模式：App 知道这个值取的是 token 在某个模式下的那一份（iOS `UIColor.ykn_x.dark`，整块强制深色的面板），
   * 与节点模式不同。只盖住这几条轴，其余轴照节点模式。
   */
  mode?: Record<string, string>;
  /** App 报这个值不是从 token 取的（`{ "literal": true, "via": … }`，没有 token），只作提示（D47）。 */
  literal?: boolean;
  /**
   * 按值挑的：App 不知道这个属性引用了哪个 token，只是在它读过的 token 里找到唯一一个取值相等的
   * （`{ "byValue": true }`，YohoHarness 的读取记录）。按值挑会撞上同值的别类 token——间距 token 正好也是 12
   * 就成了 12 号字的「绑定」——所以 token 类型与字段不符时当作没有绑定，退回值匹配。XML / GaiaX 这类真引用不带它，
   * 用错类型照样报出来。
   */
  byValue?: boolean;
}

type ReadBinding = { token: string; soft: boolean; alpha?: number; mode?: Record<string, string>; literal?: boolean; byValue?: boolean };

function readBinding(raw: unknown): ReadBinding | undefined {
  if (typeof raw === 'string' && raw) return { token: raw, soft: false };
  if (raw && typeof raw === 'object' && (raw as { literal?: unknown }).literal === true) return { token: '', soft: false, literal: true };
  if (raw && typeof raw === 'object' && typeof (raw as { token?: unknown }).token === 'string') {
    const alpha = (raw as { alpha?: unknown }).alpha;
    const mode = (raw as { mode?: unknown }).mode;
    const axes = mode && typeof mode === 'object' && !Array.isArray(mode)
      ? Object.fromEntries(Object.entries(mode).filter((e): e is [string, string] => typeof e[1] === 'string'))
      : {};
    return {
      token: (raw as { token: string }).token,
      soft: (raw as { soft?: unknown }).soft === true,
      ...((raw as { byValue?: unknown }).byValue === true ? { byValue: true } : {}),
      ...(typeof alpha === 'number' && alpha >= 0 && alpha <= 1 ? { alpha } : {}),
      ...(Object.keys(axes).length ? { mode: axes } : {}),
    };
  }
  return undefined;
}

/** token 取值的透明度换成 alpha（0–1），得到 `#AARRGGBB`；不是颜色就原样返回。 */
function withAlpha(color: string | number, alpha: number): string | number {
  const c = normalizeTokenColor(color);
  if (!c) return color;
  const aa = Math.round(alpha * 255).toString(16).toUpperCase().padStart(2, '0');
  return `#${aa}${c.slice(3)}`;
}

/** 派生透明度的比较：RGB 相同、透明度差不超过 1（0–255 取整的误差）。 */
function derivedColorEqual(actual: string | number, expected: string | number): boolean {
  const e = normalizeTokenColor(expected);
  if (typeof actual !== 'string' || !e || actual.slice(3) !== e.slice(3)) return false;
  return Math.abs(parseInt(actual.slice(1, 3), 16) - parseInt(e.slice(1, 3), 16)) <= 1;
}

/** 单个属性值的结论。`binding` 来自节点上的 `coowise.design-tokens`（●）或静态映射（◐）。 */
export function matchTokenField(
  index: CatalogIndex,
  field: DesignTokenFieldPath,
  actual: string | number,
  mode: DesignMode,
  binding?: BindingRef,
): TokenFinding | undefined {
  const type = tokenTypeForField(field);
  if (type === 'color') {
    const c = normalizeTokenColor(actual);
    if (!c) return undefined;
    actual = c;
  }
  const pool = index.byType.get(type);
  if (binding && binding.soft && !index.byName.has(binding.token)) binding = undefined;
  if (binding?.byValue && index.byName.get(binding.token)?.type !== type) binding = undefined;
  if (!binding && !pool?.length) return undefined;

  if (binding?.literal) {
    // App 报「不是 token」只作提示（D47）：照没有绑定时算，记上 literal
    const f = matchTokenField(index, field, actual, mode);
    return f ? { ...f, literal: true } : undefined;
  }

  if (binding) {
    const token = index.byName.get(binding.token);
    if (!token) return { field, actual, status: 'undefinedInMode', provenance: binding.provenance, token: binding.token, reason: 'notInCatalog' };
    const effective = binding.mode ? { ...mode, axes: { ...mode.axes, ...binding.mode } } : mode;
    const inMode = tokenValuesInMode(token, effective);
    const alpha = type === 'color' ? binding.alpha : undefined;
    const base = {
      field, actual, provenance: binding.provenance, token: token.name,
      ...(alpha !== undefined ? { alpha } : {}),
      ...(binding.mode ? { forcedMode: binding.mode } : {}),
      ...(inMode.lowConfidence ? { lowConfidence: true } : {}), ...(inMode.fallback ? { reason: 'fallbackLayer' as const } : {}),
    };
    if (!inMode.values.length) return { ...base, status: 'undefinedInMode' };
    const expected = alpha === undefined ? inMode.values : inMode.values.map((v) => withAlpha(v, alpha));
    const equal = alpha === undefined ? (v: string | number) => valuesEqual(type, actual, v) : (v: string | number) => derivedColorEqual(actual, v);
    if (expected.some(equal)) return { ...base, status: 'match' };
    return { ...base, status: 'mismatch', expected: expected[0]! };
  }

  // 值匹配只看（模式、字段、值）：一张快照里同色同号的节点成百上千，结论算一次、各给一份副本
  const key = `${modeKey(mode)}|${field}|${actual}`;
  let memo = valueMatchCache.get(index);
  if (!memo) valueMatchCache.set(index, (memo = new Map()));
  let hit = memo.get(key);
  if (!hit) {
    hit = matchByValue(pool!, field, type, actual, mode);
    if (memo.size >= VALUE_MATCH_CACHE_MAX) memo.clear();
    memo.set(key, hit);
  }
  return { ...hit };
}

/** 值匹配结论的缓存：按 catalog 索引分（索引按 catalog 对象记，见 {@link indexCatalog}）。 */
const valueMatchCache = new WeakMap<CatalogIndex, Map<string, TokenFinding>>();
const VALUE_MATCH_CACHE_MAX = 50_000;

function matchByValue(pool: readonly DesignToken[], field: DesignTokenFieldPath, type: DesignTokenType, actual: string | number, mode: DesignMode): TokenFinding {
  // 值匹配（○）：先按节点自己的模式
  const exact: DesignToken[] = [];
  let lowConfidence = false;
  let fallback = false;
  for (const token of pool) {
    const inMode = tokenValuesInMode(token, mode);
    if (inMode.values.some((v) => valuesEqual(type, actual, v))) {
      exact.push(token);
      lowConfidence ||= inMode.lowConfidence;
      fallback ||= inMode.fallback;
    }
  }
  if (exact.length) {
    const ranked = rankTokens(exact, field);
    return {
      field, actual, provenance: 'value',
      status: ranked.length === 1 ? 'match' : 'ambiguous',
      ...rankedFields(ranked, field),
      ...(fallback ? { reason: 'fallbackLayer' as const } : {}),
      ...(lowConfidence ? { lowConfidence: true } : {}),
    };
  }

  // 对不上：再看别的模式 / 别的宽度档（D45）。命中记 ○ 并写明在哪，不判 ✕
  // sameGroup：条件适用于本模式、只是没选中（别的宽度档，或有更具体的取值时没用到的兜底层）
  const elsewhere: Array<{ token: DesignToken; hit: ElsewhereHit }> = [];
  for (const token of pool) {
    const hit = elsewhereHit(token, type, actual, mode);
    if (hit) elsewhere.push({ token, hit });
  }
  if (elsewhere.length) {
    const ranked = rankTokens([...new Set(elsewhere.map((e) => e.token))], field);
    const top = elsewhere.find((e) => e.token === ranked[0])!;
    return {
      field, actual, provenance: 'value',
      status: ranked.length === 1 ? 'match' : 'ambiguous',
      ...rankedFields(ranked, field),
      ...elsewhereReason(top.hit),
    };
  }

  // 哪里都对不上：不在色板，给本模式里最近的那个（本模式一个取值都没有就在全部取值里找）
  const best = nearestToken(pool, type, actual, mode, field);
  return { field, actual, provenance: 'value', status: 'offPalette', ...(best ? { nearest: best } : {}) };
}

interface ElsewhereHit { when: Record<string, string>; sameGroup: boolean }

/** 本模式里对不上的 token 在哪条取值上对上了。sameGroup：条件适用于本模式、只是没选中（别的宽度档 / 没用到的兜底层）。 */
function elsewhereHit(token: DesignToken, type: DesignTokenType, actual: string | number, mode: DesignMode): ElsewhereHit | undefined {
  const hits = token.values.filter((v) => valuesEqual(type, actual, v.value));
  if (!hits.length) return undefined;
  const inGroup = hits.find((v) => whenApplies(v.when, mode.axes).ok);
  return { when: (inGroup ?? hits[0]!).when, sameGroup: inGroup !== undefined };
}

function elsewhereReason(hit: ElsewhereHit): Pick<TokenFinding, 'reason' | 'matchedWhen'> {
  if (!hit.sameGroup) return { reason: 'otherMode', matchedWhen: hit.when };
  return { reason: Object.keys(hit.when).length === 0 ? 'fallbackLayer' : 'otherWidthTier' };
}

function nearestToken(
  pool: readonly DesignToken[], type: DesignTokenType, actual: string | number, mode: DesignMode, field: DesignTokenFieldPath,
): { token: string; delta: string } | undefined {
  let best: { token: DesignToken; d: number; value: string | number } | undefined;
  const consider = (token: DesignToken, values: Array<string | number>): void => {
    for (const v of values) {
      const d = distance(type, actual, v);
      if (!Number.isFinite(d)) continue;
      // 一样近（同一个取值的几个 token）时按候选排序挑，基础色排后面
      if (!best || d < best.d || (d === best.d && compareRank(rankKey(token, field), rankKey(best.token, field)) < 0)) best = { token, d, value: v };
    }
  };
  for (const token of pool) consider(token, tokenValuesInMode(token, mode).values);
  if (!best) for (const token of pool) consider(token, token.values.map((v) => v.value));
  const found = best as { token: DesignToken; d: number; value: string | number } | undefined;
  return found ? { token: found.token.name, delta: formatDelta(type, found.d, actual, found.value) } : undefined;
}

/** token → 引用它的离节点最近的类：离几层（0 = 节点自己的类）、哪个类。 */
type TokenOwners = ReadonlyMap<string, { distance: number; owner: string }>;
/** 字段 → token → 出自哪个调用点（`宿主.字段` 之类，给面板说依据）。 */
/** 一个节点的一个字段对上的调用点事实：设成过的 token（→ 来源），与写死过的值。 */
interface FieldFacts {
  tokens: ReadonlyMap<string, string>;
  literals: ReadonlyArray<{ value: string | number; source: string }>;
}
type NodeFacts = ReadonlyMap<DesignTokenFieldPath, FieldFacts>;

/**
 * 收窄值匹配（◐）：同值的 token 里，按下面的依据从强到弱只剩一个时定为它（provenance `static`），否则在同一层级里把
 * 有依据的排到前面、结论仍是 ○（见 {@link TokenStaticBasis}；层级不动，见 {@link rankBand}）：
 * 1. 调用点事实——节点所在句柄的这个属性在代码里设成过的 token；
 * 2. 源码引用——节点自己与祖先的类引用过的 token，离节点最近的类为准；只有祖先引用的定成「可能」。
 * 只排序、不定 ◐ 的两种：App 报了 `literal`（两边说法相反）；值只在别的模式 / 别的宽度档对上（D45：代码用了 X、
 * 取到的却不是本模式那一份，是模式 bug 或模式判错，定成 ◐ 会把它藏进确定的一档）。换了排第一的 token 时，
 * 原因与命中条件按它重算。
 */
function narrowStatic(f: TokenFinding, owners: TokenOwners, fieldFacts: FieldFacts | undefined, index: CatalogIndex, mode: DesignMode): TokenFinding {
  const hard = hardcodedFrom(f, fieldFacts, index, mode);
  if (hard) return hard;
  const facts = fieldFacts?.tokens;
  if (f.provenance !== 'value' || (f.status !== 'match' && f.status !== 'ambiguous') || !f.token) return f;
  if (!owners.size && !facts?.size) return f;
  const entries: TokenCandidate[] = [
    { token: f.token, why: f.why ?? 'value', ...(f.usage ? { usage: f.usage } : {}) },
    ...(f.candidates ?? []),
  ];
  const { candidates: _c, why: _w, usage: _u, reason: _r, matchedWhen: _m, ...rest } = f;
  const type = tokenTypeForField(f.field);
  const inMode = (name: string): boolean => {
    const token = index.byName.get(name);
    return !!token && tokenValuesInMode(token, mode).values.some((v) => valuesEqual(type, f.actual, v));
  };
  const promote = (name: string, basis: TokenStaticBasis): TokenFinding => ({
    ...rest, ...(f.reason ? { reason: f.reason } : {}), status: 'match', provenance: 'static',
    token: index.byName.get(name)?.name ?? name, staticBasis: basis,
  });

  // 事实给的是「代码可能设的几个 token」（三目、分支、闭包）：只留本模式下取值等于实际值的，剩一个就是它
  const coded = facts?.size ? entries.filter((e) => facts.has(e.token)) : [];
  const codedHere = coded.filter((e) => inMode(e.token));
  if (codedHere.length === 1 && !f.literal) {
    return promote(codedHere[0]!.token, { kind: 'code', source: facts!.get(codedHere[0]!.token)! });
  }
  const referenced = entries.filter((e) => owners.has(e.token));
  if (!coded.length && referenced.length) {
    const nearest = Math.min(...referenced.map((e) => owners.get(e.token)!.distance));
    const closest = referenced.filter((e) => owners.get(e.token)!.distance === nearest && inMode(e.token));
    if (closest.length === 1 && !f.literal) {
      const { owner, distance } = owners.get(closest[0]!.token)!;
      return promote(closest[0]!.token, distance === 0 ? { kind: 'class', source: owner } : { kind: 'ancestor', source: owner, distance });
    }
  }
  if (!coded.length && !referenced.length) return f;
  // 排序：层级照值匹配的排法不动（基础色总在语义名后面），同一档里调用点事实在前，再按源码引用远近，没依据的照原序
  const band = (e: TokenCandidate): number => { const token = index.byName.get(e.token); return token ? rankBand(token, f.field) : 0; };
  const rank = (e: TokenCandidate): number => (facts?.has(e.token) ? -1 : owners.get(e.token)?.distance ?? Number.POSITIVE_INFINITY);
  const ordered = [...entries].sort((a, b) => band(a) - band(b) || rank(a) - rank(b));
  const top = ordered[0]!;
  const moved = top.token !== f.token ? index.byName.get(top.token) : undefined;
  const hit = moved && !inMode(top.token) ? elsewhereHit(moved, type, f.actual, mode) : undefined;
  const why = hit ? elsewhereReason(hit) : { ...(f.reason ? { reason: f.reason } : {}), ...(f.matchedWhen ? { matchedWhen: f.matchedWhen } : {}) };
  return {
    ...rest, ...why, token: top.token, why: top.why, ...(top.usage ? { usage: top.usage } : {}),
    candidates: ordered.slice(1),
  };
}

/**
 * 写死（D49）：没有 App 绑定的行，实际值等于这个句柄在代码里写死过的值，且同句柄设过的 token 没有一个在本模式下
 * 取值等于实际值（分支里一边 token、一边写死时，看实际值走的是哪边）。同值的 token 留在 `candidates` 里供参考。
 */
function hardcodedFrom(f: TokenFinding, facts: FieldFacts | undefined, index: CatalogIndex, mode: DesignMode): TokenFinding | undefined {
  if (f.provenance !== 'value' || !facts?.literals.length) return undefined;
  if (f.status !== 'match' && f.status !== 'ambiguous' && f.status !== 'offPalette') return undefined;
  const type = tokenTypeForField(f.field);
  const hit = facts.literals.find((l) => valuesEqual(type, f.actual, typeof l.value === 'string' ? normalizeTokenColor(l.value) ?? l.value : l.value));
  if (!hit) return undefined;
  const inMode = (name: string): boolean => {
    const token = index.byName.get(name);
    return !!token && tokenValuesInMode(token, mode).values.some((v) => valuesEqual(type, f.actual, v));
  };
  for (const name of facts.tokens.keys()) if (inMode(name)) return undefined;
  const same = [f.token, ...(f.candidates ?? []).map((c) => c.token)].filter((t): t is string => !!t && inMode(t));
  const { token: _t, why: _w, usage: _u, candidates: _c, nearest: _n, reason: _r, matchedWhen: _m, ...rest } = f;
  return {
    ...rest, status: 'hardcoded', provenance: 'static', literalBasis: { source: hit.source },
    ...(same.length ? { candidates: same.map((token) => ({ token, why: 'value' })) } : {}),
  };
}

/** 类名的简名：去掉包名 / 模块名，内部类取最内层（`com.x.Outer$Inner` → `Inner`、`Module.View` → `View`）。 */
export function simpleClassName(name: string): string {
  // 匿名类 `Foo$1` 算外层的 `Foo`：事实与祖先链都按外层类对
  return name.split(/[.$]/).filter((s) => s && !/^\d+$/.test(s)).pop() ?? name;
}

function factHost(name: string): string {
  return name.split('$').filter((part) => !/^\d+$/.test(part)).join('$');
}

/** ivar 名的口径：Swift lazy 属性的存储名、ObjC 前导下划线都去掉。 */
function factIvar(name: string): string {
  return name.replace(/^\$__lazy_storage_\$_/, '').replace(/^_/, '');
}

interface FactIndex {
  byIvar: Map<string, DesignTokenFact[]>;
  bySelf: Map<string, DesignTokenFact[]>;
  byId: Map<string, DesignTokenFact[]>;
}

function indexFacts(facts: readonly DesignTokenFact[]): FactIndex {
  const out: FactIndex = { byIvar: new Map(), bySelf: new Map(), byId: new Map() };
  const push = (m: Map<string, DesignTokenFact[]>, k: string, f: DesignTokenFact): void => { const list = m.get(k); if (list) list.push(f); else m.set(k, [f]); };
  for (const f of facts) {
    if (!f.qhost) continue;
    const host = factHost(f.qhost);
    if (f.ivar) push(out.byIvar, `${host}|${factIvar(f.ivar)}`, f);
    if (f.self) push(out.bySelf, host, f);
    if (f.id) push(out.byId, f.id, f);
  }
  return out;
}

export interface MatchSnapshotOptions {
  /** 整张快照的模式：插件 `context` 或调用方指定的轴；节点上的 `coowise.design-mode` 会覆盖它。 */
  axes?: Record<string, string>;
  /** 量不到时可由调用方给；缺省按 {@link snapshotWindowWidthDp}。 */
  windowWidthDp?: number;
  /**
   * 类名 → 这个类在源码里引用过的 token 名（插件 `annotate` 给的静态索引）。节点自己与祖先的类引用过的 token
   * 用来收窄值匹配（◐）；类名与快照里节点的 `className` 一致。
   */
  references?: Readonly<Record<string, readonly string[]>>;
  /** 调用点事实（插件 `annotate` 给）：比源码引用强，先用。 */
  facts?: readonly DesignTokenFact[];
}

export interface SnapshotTokenResult {
  catalog: { id: string; version: string };
  mode: DesignMode;
  /** App 报的记录完整度（`coowise.design-recording`，取 key window 的根，没有就取树上第一个）。 */
  recording?: DesignTokenRecording;
  nodes: NodeTokenFindings[];
  coverage: TokenCoverage;
}

/** 整张快照跑一遍：模式沿树继承，节点上的绑定优先，其余值匹配。 */
export function matchSnapshotTokens(snapshot: Snapshot, catalog: DesignTokenCatalog, options: MatchSnapshotOptions = {}): SnapshotTokenResult {
  const index = indexCatalog(catalog);
  const width = options.windowWidthDp ?? snapshotWindowWidthDp(snapshot);
  const rootMode: DesignMode = { axes: { ...(options.axes ?? {}) }, ...(width !== undefined ? { windowWidthDp: width } : {}) };
  const shared = snapshot.sharedAssociatedData;
  const nodes: NodeTokenFindings[] = [];
  const all: TokenFinding[] = [];
  let skippedRows = 0;
  // App 通常把模式报在 key window 的根上（合成根之下一层）：整张快照的模式取它，段头才不显示「未知」。
  // 别的子树上报（如某页强制深色）只管那棵子树，不当整张快照的模式。
  const keyRoot = snapshot.windows?.find((w) => w.isKeyWindow)?.rootRuntimeId;
  let keyRootMode: DesignMode | undefined;
  let keyRootRecording: DesignTokenRecording | undefined;
  let firstRecording: DesignTokenRecording | undefined;

  const references = options.references ?? {};
  const canonical = (name: string): string => index.byName.get(name)?.name ?? name;
  const factIndex = options.facts?.length ? indexFacts(options.facts) : undefined;
  /** 祖先链上的类与句柄宿主：view id 事实要求宿主在这条链上（id 在整个 App 里会重名）。 */
  const contextHosts: string[] = [];
  const runtimeHost = (qualified: string | undefined, native: string): string | undefined => {
    const name = qualified ?? (snapshot.device.platform === 'android' && native.includes('.') ? native : undefined);
    return name ? factHost(name) : undefined;
  };
  const classHosts = (node: ViewNode): string[] => {
    const own = runtimeHost(node.debug?.qualifiedClassName, node.className);
    const chain = node.debug?.qualifiedClassChain ?? (snapshot.device.platform === 'android' ? node.debug?.classChain : undefined) ?? [];
    return [...new Set([...(own ? [own] : []), ...chain.map((name) => runtimeHost(node.debug?.qualifiedClassChain ? name : undefined, name)).filter((name): name is string => !!name)])];
  };
  const nodeFacts = (node: ViewNode): NodeFacts | undefined => {
    if (!factIndex) return undefined;
    const out = new Map<DesignTokenFieldPath, { tokens: Map<string, string>; literals: Array<{ value: string | number; source: string }> }>();
    const add = (f: DesignTokenFact, source: string): void => {
      let m = out.get(f.field);
      if (!m) out.set(f.field, (m = { tokens: new Map(), literals: [] }));
      for (const t of f.tokens) if (!m.tokens.has(canonical(t))) m.tokens.set(canonical(t), source);
      for (const value of f.literals ?? []) m.literals.push({ value, source });
    };
    for (const t of node.debug?.ivarTraces ?? []) {
      const host = runtimeHost(t.qualifiedHostClassName, t.hostClassName);
      if (!host) continue;
      for (const f of factIndex.byIvar.get(`${host}|${factIvar(t.ivarName)}`) ?? []) add(f, `${simpleClassName(f.host)}.${factIvar(t.ivarName)}`);
    }
    for (const cls of classHosts(node)) {
      for (const f of factIndex.bySelf.get(cls) ?? []) add(f, simpleClassName(f.host));
    }
    const id = node.debug?.resourceId?.split('/').pop();
    if (id) {
      for (const f of factIndex.byId.get(id) ?? []) {
        if (contextHosts.includes(factHost(f.qhost ?? f.host))) add(f, `${simpleClassName(f.host)}#${id}`);
      }
    }
    return out.size ? out : undefined;
  };
  const visit = (node: ViewNode, inherited: DesignMode, parentOwners: TokenOwners): void => {
    if (node.state?.visible === false) return;
    // token → 引用它的最近的类离本节点几层：祖先的远一层，本节点的类引用的是 0
    const own = references[node.className];
    const owners = new Map<string, { distance: number; owner: string }>();
    for (const [token, o] of parentOwners) owners.set(token, { distance: o.distance + 1, owner: o.owner });
    for (const token of own ?? []) owners.set(canonical(token), { distance: 0, owner: simpleClassName(node.className) });
    const controller = runtimeHost(node.debug?.qualifiedHostViewController, node.debug?.hostViewController ?? '');
    const traces = (node.debug?.ivarTraces ?? []).map((trace) => runtimeHost(trace.qualifiedHostClassName, trace.hostClassName)).filter((host): host is string => !!host);
    const pushed = [...classHosts(node), ...traces, ...(controller ? [controller] : [])];
    contextHosts.push(...pushed);
    const report = readModeReport(findCategory(node, DESIGN_MODE_ASSOCIATED_DATA, shared));
    const mode = mergeMode(inherited, report);
    if (report && keyRoot !== undefined && node.identity.runtimeId === keyRoot) keyRootMode = mode;
    const recording = readRecordingReport(findCategory(node, DESIGN_RECORDING_ASSOCIATED_DATA, shared));
    if (recording) {
      firstRecording ??= recording;
      if (keyRoot !== undefined && node.identity.runtimeId === keyRoot) keyRootRecording = recording;
    }
    // 零面积的节点自己画不出东西（GaiaX 收起的图标是 0×0，字号停在没套样式时的值），与 DESIGN 视图一样不出结论；
    // 子节点可能画在外面，照常往下走
    const drawable = node.frame !== undefined && node.frame.w > 0 && node.frame.h > 0;
    if (!node.synthetic && !node.contentUnavailable && drawable) {
      const bindings = findCategory(node, DESIGN_TOKENS_ASSOCIATED_DATA, shared) ?? {};
      const coded = nodeFacts(node);
      const findings: TokenFinding[] = [];
      for (const { field, value } of extractTokenFields(node)) {
        const bound = readBinding(bindings[field]);
        const finding = matchTokenField(index, field, value, mode, bound ? {
          token: bound.token, provenance: 'runtime', ...(bound.soft ? { soft: true } : {}), ...(bound.byValue ? { byValue: true } : {}),
          ...(bound.alpha !== undefined ? { alpha: bound.alpha } : {}),
          ...(bound.mode ? { mode: bound.mode } : {}), ...(bound.literal ? { literal: true } : {}),
        } : undefined);
        if (finding) findings.push(narrowStatic(finding, owners, coded?.get(field), index, mode));
        else skippedRows++;
      }
      if (findings.length) {
        nodes.push({ runtimeId: node.identity.runtimeId, stablePath: node.identity.stablePath, className: node.className, mode, findings });
        all.push(...findings);
      }
    }
    for (const child of node.children ?? []) visit(child, mode, owners);
    contextHosts.length -= pushed.length;
  };
  if (snapshot.rootView) visit(snapshot.rootView, rootMode, new Map());

  const recording = keyRootRecording ?? firstRecording;
  return {
    catalog: { id: catalog.id, version: catalog.version }, mode: keyRootMode ?? rootMode,
    ...(recording ? { recording } : {}), nodes, coverage: summarizeTokenCoverage(all, skippedRows),
  };
}

// ───────────────────────── 跨模式配对（D46） ─────────────────────────

/**
 * 同一 `stablePath` 出现在两张模式不同的快照里，候选取交集（原「明暗配对」）。core 不需要知道是哪条轴不同。
 * 只收窄 `a` 里的值匹配多候选；交集为空时保持原样（说明两张里有一张不是同一个元素或模式判错）。
 */
export function pairAcrossModes(a: SnapshotTokenResult, b: SnapshotTokenResult): SnapshotTokenResult {
  const other = new Map<string, Map<string, TokenFinding>>();
  for (const n of b.nodes) other.set(n.stablePath, new Map(n.findings.map((f) => [f.field, f])));
  const names = (f: TokenFinding): string[] => [f.token, ...(f.candidates ?? []).map((c) => c.token)].filter((x): x is string => !!x);
  const nodes = a.nodes.map((n) => {
    const peer = other.get(n.stablePath);
    if (!peer) return n;
    const findings = n.findings.map((f) => {
      const p = peer.get(f.field);
      if (f.status !== 'ambiguous' || !p || p.status === 'offPalette') return f;
      const keep = new Set(names(p));
      const narrowed = names(f).filter((t) => keep.has(t));
      if (!narrowed.length || narrowed.length === names(f).length) return f;
      const known = new Map<string, TokenCandidate>((f.candidates ?? []).map((c) => [c.token, c]));
      if (f.token) known.set(f.token, { token: f.token, why: f.why ?? 'value', ...(f.usage ? { usage: f.usage } : {}) });
      const entry = (t: string): TokenCandidate => known.get(t) ?? { token: t, why: 'value' };
      const { candidates: _drop, why: _why, usage: _usage, ...rest } = f;
      const first = entry(narrowed[0]!);
      const next: TokenFinding = {
        ...rest, status: narrowed.length === 1 ? 'match' : 'ambiguous',
        token: first.token, why: first.why, ...(first.usage ? { usage: first.usage } : {}),
      };
      if (narrowed.length > 1) next.candidates = narrowed.slice(1).map(entry);
      return next;
    });
    return { ...n, findings };
  });
  return { ...a, nodes, coverage: summarizeTokenCoverage(nodes.flatMap((n) => n.findings), a.coverage.skippedRows) };
}

// ───────────────────────── 覆盖率（D43 / §4.9.5） ─────────────────────────

function emptyCounts(): TokenCoverageCounts {
  return { rows: 0, tagged: 0, certain: 0, inPalette: 0 };
}

function addCounts(c: TokenCoverageCounts, f: TokenFinding): void {
  c.rows++;
  if (f.status === 'match' || f.status === 'mismatch' || f.status === 'ambiguous') c.tagged++;
  if ((f.provenance === 'runtime' || (f.provenance === 'static' && f.staticBasis?.kind !== 'ancestor')) && f.status === 'match') c.certain++;
  if (f.status === 'match' || f.status === 'ambiguous') c.inPalette++;
}

export function summarizeTokenCoverage(findings: readonly TokenFinding[], skippedRows = 0): TokenCoverage {
  const cov: TokenCoverage = {
    ...emptyCounts(),
    byStatus: { match: 0, mismatch: 0, ambiguous: 0, offPalette: 0, undefinedInMode: 0, hardcoded: 0 },
    byProvenance: { runtime: 0, static: 0, value: 0 },
    byReason: {},
    byField: {},
    lowConfidence: 0,
    literal: 0,
    likely: 0,
    skippedRows,
  };
  for (const f of findings) {
    addCounts(cov, f);
    cov.byStatus[f.status]++;
    cov.byProvenance[f.provenance]++;
    if (f.reason) cov.byReason[f.reason] = (cov.byReason[f.reason] ?? 0) + 1;
    if (f.lowConfidence) cov.lowConfidence++;
    if (f.literal) cov.literal++;
    if (f.provenance === 'static' && f.staticBasis?.kind === 'ancestor' && f.status === 'match') cov.likely++;
    const key = (f.field.startsWith('style.gradient.') ? 'style.gradient.0' : f.field) as DesignTokenFieldPath;
    const fc = cov.byField[key] ?? emptyCounts();
    addCounts(fc, f);
    cov.byField[key] = fc;
  }
  return cov;
}

/** 多张快照的覆盖率相加（CLI `tokens coverage --all` 用）。 */
export function mergeTokenCoverage(items: readonly TokenCoverage[]): TokenCoverage {
  const out = summarizeTokenCoverage([], 0);
  for (const c of items) {
    out.rows += c.rows; out.tagged += c.tagged; out.certain += c.certain; out.inPalette += c.inPalette;
    out.lowConfidence += c.lowConfidence; out.literal += c.literal; out.likely += c.likely ?? 0; out.skippedRows += c.skippedRows;
    for (const k of Object.keys(c.byStatus) as TokenFindingStatus[]) out.byStatus[k] += c.byStatus[k];
    for (const k of Object.keys(c.byProvenance) as TokenProvenance[]) out.byProvenance[k] += c.byProvenance[k];
    for (const [k, v] of Object.entries(c.byReason) as Array<[TokenFindingReason, number]>) out.byReason[k] = (out.byReason[k] ?? 0) + v;
    for (const [k, v] of Object.entries(c.byField) as Array<[DesignTokenFieldPath, TokenCoverageCounts]>) {
      const t = out.byField[k] ?? emptyCounts();
      t.rows += v.rows; t.tagged += v.tagged; t.certain += v.certain; t.inPalette += v.inPalette;
      out.byField[k] = t;
    }
  }
  return out;
}

// ───────────────────────── 校验（安装期 / 插件返回值） ─────────────────────────

const TOKEN_TYPES: readonly DesignTokenType[] = ['color', 'fontSize', 'fontWeight', 'lineHeight', 'spacing', 'radius', 'size', 'opacity'];

/** catalog 结构校验：返回问题列表，空数组即通过。插件返回的 catalog 先过它再进匹配器。 */
export function validateDesignTokenCatalog(raw: unknown): string[] {
  const problems: string[] = [];
  const c = raw as Partial<DesignTokenCatalog> | null;
  if (!c || typeof c !== 'object') return ['catalog 不是对象'];
  if (typeof c.id !== 'string' || !c.id) problems.push('缺 id');
  if (typeof c.version !== 'string' || !c.version) problems.push('缺 version');
  if (!c.modes || typeof c.modes !== 'object') problems.push('缺 modes');
  if (!Array.isArray(c.tokens)) return [...problems, 'tokens 不是数组'];
  const modes = c.modes ?? {};
  for (const t of c.tokens) {
    if (!t || typeof t.name !== 'string' || !t.name) { problems.push('有 token 缺 name'); continue; }
    if (!TOKEN_TYPES.includes(t.type)) problems.push(`${t.name}：type 不合法`);
    if (!Array.isArray(t.values) || !t.values.length) { problems.push(`${t.name}：没有取值`); continue; }
    for (const v of t.values) {
      for (const [axis, val] of Object.entries(v.when ?? {})) {
        if (!modes[axis]?.includes(val)) problems.push(`${t.name}：when 用了未声明的 ${axis}=${val}`);
      }
      if (t.type === 'color' ? !normalizeTokenColor(v.value) : !isNum(v.value)) problems.push(`${t.name}：取值格式不对`);
    }
    if (problems.length > 50) return [...problems, '……问题太多，后面不再列'];
  }
  return problems;
}

// ───────────────────────── HTTP 交付（GET /api/v1/snapshots/:id/design-tokens） ─────────────────────────

/**
 * - `noProvider`：没有已启用的插件声明 `contributes.designTokens`，属性面板不出设计 Token 段（D33）；
 * - `noCatalog`：有插件声明了，但本端没有 catalog，段内写「未提供 {platform} catalog」；
 * - `invalidCatalog`：插件返回的 catalog 过不了结构校验，`problems` 列出前几条。
 */
export type SnapshotDesignTokensStatus = 'ok' | 'noProvider' | 'noCatalog' | 'invalidCatalog';

export interface SnapshotDesignTokensResponse {
  snapshotId: string;
  platform: string;
  status: SnapshotDesignTokensStatus;
  provider?: { pluginId: string; pluginVersion: string };
  catalog?: { id: string; version: string; platform?: string; modeLabels?: Record<string, Record<string, string>> };
  /** 这个插件给本端备的全部 catalog（插件没列就省略）；请求时用 `catalog` 参数选。 */
  catalogVersions?: DesignTokenCatalogVersion[];
  /**
   * 这次用的调用点事实（插件 `annotate` 给，◐ 的强依据）：条数、从哪来（如「构建 59280822」「源码」）；
   * `pending` 表示这个包的构建事实还在准备，先用的是兜底那份。
   */
  facts?: { count: number; source?: string; pending?: boolean };
  problems?: string[];
  /** 整张快照的模式；节点上的子树上报另算，见各节点的 `mode`。 */
  mode?: DesignMode;
  /** 轴从哪来（D45）：请求指定 › 插件 context › 没有。窗口宽总是量出来的。 */
  modeSource?: 'request' | 'context' | 'none';
  pairedWith?: string;
  /** App 侧记录的完整度（App 报了才有）：`partial` 时绑定少一截，重启 App 可补全。 */
  recording?: DesignTokenRecording;
  coverage?: TokenCoverage;
  /** `summary=1` 时省略。 */
  nodes?: NodeTokenFindings[];
}

/**
 * 解析 `mode` 参数：逗号分隔的 `axis:value`（也认 `axis=value`）。空串返回 undefined；格式不对抛错，
 * 由调用方转成 400。轴名与取值照样当不透明字符串，不在这里校验 catalog 有没有这条轴。
 */
export function parseDesignModeQuery(text: string | null | undefined): Record<string, string> | undefined {
  if (!text || !text.trim()) return undefined;
  const axes: Record<string, string> = {};
  for (const part of text.split(',')) {
    const m = /^\s*([^:=\s]+)\s*[:=]\s*([^:=\s]+)\s*$/.exec(part);
    if (!m) throw new Error(`mode 写法是 axis:value，逗号分隔；看不懂「${part.trim()}」`);
    axes[m[1]!] = m[2]!;
  }
  return axes;
}

// ───────────────────────── provider annotate 返回的形状校验（原 server design-tokens service） ─────────────────────────

/** annotate 返回的 `references`：形状不对的条目丢掉。 */
export function readReferences(raw: unknown): Record<string, string[]> | undefined {
  const refs = raw && typeof raw === 'object' ? (raw as { references?: unknown }).references : undefined;
  if (!refs || typeof refs !== 'object' || Array.isArray(refs)) return undefined;
  const out: Record<string, string[]> = {};
  for (const [cls, tokens] of Object.entries(refs)) {
    if (!Array.isArray(tokens)) continue;
    const names = tokens.filter((t): t is string => typeof t === 'string' && t.length > 0);
    if (names.length) out[cls] = names;
  }
  return Object.keys(out).length ? out : undefined;
}

const MAX_FACTS = 50_000;

/**
 * annotate 返回的 `facts`（调用点事实）：形状不对的条目丢掉；一条至少要有一个句柄（ivar / id / self）。
 * `factsSource` 说明事实从哪来，`pending` 表示这次构建的事实还在准备、先给的是兜底那份。
 */
export function readFacts(raw: unknown): { facts?: DesignTokenFact[]; source?: string; pending?: boolean } {
  const r = raw && typeof raw === 'object' ? raw as { facts?: unknown; factsSource?: unknown; pending?: unknown } : {};
  const out: DesignTokenFact[] = [];
  for (const item of Array.isArray(r.facts) ? r.facts : []) {
    if (out.length >= MAX_FACTS) break;
    const f = item && typeof item === 'object' ? item as Record<string, unknown> : {};
    const str = (v: unknown): string | undefined => (typeof v === 'string' && v.trim() ? v.trim() : undefined);
    const host = str(f.host);
    const qhost = str(f.qhost);
    if (f.qhost !== undefined && !qhost) continue;
    const field = str(f.field);
    const tokens = Array.isArray(f.tokens) ? f.tokens.filter((t): t is string => typeof t === 'string' && t.length > 0) : [];
    // 写死的值（D49）：颜色 #AARRGGBB，数值有限
    const literals = Array.isArray(f.literals)
      ? f.literals.filter((v): v is string | number => (typeof v === 'string' && /^#[0-9A-Fa-f]{8}$/.test(v)) || (typeof v === 'number' && Number.isFinite(v)))
      : [];
    const ivar = str(f.ivar);
    const id = str(f.id);
    if (!host || !field || (!tokens.length && !literals.length) || (!ivar && !id && f.self !== true)) continue;
    out.push({
      host, ...(qhost ? { qhost } : {}), field: field as DesignTokenFieldPath, tokens, ...(literals.length ? { literals } : {}),
      ...(ivar ? { ivar } : {}), ...(id ? { id } : {}), ...(f.self === true ? { self: true } : {}),
    });
  }
  const source = typeof r.factsSource === 'string' && r.factsSource ? r.factsSource : undefined;
  return { ...(out.length ? { facts: out } : {}), ...(source ? { source } : {}), ...(r.pending === true ? { pending: true } : {}) };
}

