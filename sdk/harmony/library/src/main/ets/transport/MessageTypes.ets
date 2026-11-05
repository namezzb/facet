import { AssociatedDataCategory } from '../ViewDataProvider';

// Wire protocol types — matches iOS/Android SDKs exactly

export interface WsRequest {
  type: string;
  method: string;
  tag: number;
  params?: Record<string, Object>;
}

export interface WsError {
  code: string;
  message: string;
}

export interface WsResponse {
  type: string;
  tag: number;
  result?: Object;
  error?: WsError;
}

export interface WsEventEnvelope {
  type: string;
  event: string;
  data: Object;
}

// --- Result types ---

export interface GetDeviceInfoResult {
  deviceType: string;
  deviceName: string;
  deviceModel: string;
  modelIdentifier: string;
  osVersion: string;
  appBundleId: string;
  appVersion: string;
  screenWidth: number;
  screenHeight: number;
  screenScale: number;
  sdkVersion: number;
  /** SDK 包版本（hvigor 生成的 HAR_VERSION；MTL 发布构建先按 MUPP_VERSION_NAME 改写 oh-package.json5）。 */
  sdkPackageVersion?: string;
  devicePluginRuntimeVersion?: string;
  applicationDeviceId?: string;
  stableDeviceId: string;
  harmonyWallTsMs: number;
  applicationState: number;
}

export interface GetScreenshotResult {
  base64: string;
  width: number;
  height: number;
  format: string;
}

export interface RectPayload {
  x: number;
  y: number;
  width: number;
  height: number;
}

export interface DisplayItem {
  associatedData?: AssociatedDataCategory[];
  associatedDataScope?: 'self' | 'subtree';
  windowLevel?: number;
  visibilityScope?: string;
  domEvidence?: Record<string, Object>;
  arkuiInput?: Record<string, Object>;
  paintEvidence?: Record<string, Object>;
  source?: string;
  webviewDebug?: Record<string, string>;
  representedAsKeyWindow?: boolean;
  properties?: Record<string, Object>;
  cls: string;
  oid: number;
  frame: RectPayload;
  bounds: RectPayload;
  alpha: number;
  isHidden: boolean;
  accessibilityIdentifier?: string;
  accessibilityLabel?: string;
  text?: string;
  click?: boolean;
  longClick?: boolean;
  enabled?: boolean;
  selected?: boolean;
  focused?: boolean;
  focusable?: boolean;
  editable?: boolean;
  editing?: boolean;
  value?: string;
  placeholder?: string;
  scrollable?: boolean;
  scrollDirection?: string;
  backgroundColor?: string;
  cornerRadius?: number;
  textColor?: string;
  textSize?: number;
  textFont?: string;
  textWeight?: number;
  textMaxLines?: number;
  textAlignment?: string;
  lineHeight?: number;
  lineCount?: number;
  clipsToBounds?: boolean;
  scrollOffsetX?: number;
  scrollOffsetY?: number;
  contentWidth?: number;
  contentHeight?: number;
  elevation?: number;
  rotation?: number;
  scaleX?: number;
  scaleY?: number;
  borderWidth?: number;
  /**
   * planning/290 —— 四边**分别**的边框宽度。ArkUI 的 `.border()` 允许
   * `{ width: { bottom: 1 } }` 这种只画一条分隔线的写法，单值 `borderWidth` 表达不了；
   * 原来遇到四边对象只取 `top`，`{ bottom: 1 }` 就被静默丢成「没有边框」（§11.2-C）。
   * 四边同宽时仍只发 `borderWidth`，不重复。
   */
  borderWidthTop?: number;
  borderWidthRight?: number;
  borderWidthBottom?: number;
  borderWidthLeft?: number;
  borderColor?: string;
  /**
   * planning/290 Phase 2 —— ArkUI 是三端里唯一同时有真 padding 和真 margin 的：
   * 两者都是组件属性，直接从 `$attrs` 读。单位 vp，与 frame 同一坐标系。
   */
  paddingTop?: number;
  paddingLeft?: number;
  paddingBottom?: number;
  paddingRight?: number;
  marginTop?: number;
  marginLeft?: number;
  marginBottom?: number;
  marginRight?: number;
  /** SDK 从系统信号(如 avoidArea)合成、非真实视图树节点(软键盘)。 */
  virtual?: boolean;
  subitems: DisplayItem[];
}

export interface HierarchyAppInfo {
  deviceType: string;
  screenScale: number;
  appState: string;
}

export interface HierarchySnapshotResult {
  sharedAssociatedData?: Record<string, Object>;
  appInfo: HierarchyAppInfo;
  displayItems: DisplayItem[];
  /** Bracket-matched application window order, or an explicit unknown reason. */
  windowOrder?: Record<string, Object>;
  /** Measured phases of this capture; a phase that did not run is absent, never 0. */
  captureDiagnostics?: Record<string, Object>;
  /**
   * 本采集器的**状态口径声明**（planning/314 §3.3）。谁采集谁声明，口径跟着采集实现走。
   * 取值见 `HARMONY_STATE_COVERAGE`。
   */
  stateCoverage?: Record<string, string>;
}

/**
 * HarmonyOS SDK 的状态口径（planning/314 §3.3）。每一档都对应 `HierarchyCollector.convertNode`
 * 里的实际判据，改判据时**必须**同步改这里。
 *
 * 点击/长按/滚动只能从 `attrs['onClick']` / `attrs['onLongPress']` 的有无与容器类型推出来，
 * 推不出「明确不可点」——所以是 `positive-only` 而不是 `full`。其余状态走 `getBooleanField`，
 * ArkUI Inspector 给了就真假都报。
 */
export const HARMONY_STATE_COVERAGE: Record<string, string> = {
  'clickable': 'positive-only',
  'longClickable': 'positive-only',
  'scrollable': 'positive-only',
  'horizontalScroll': 'full', // scrollDirection 的 horizontal/vertical 在归一化后分别为 true/false
  'enabled': 'full',
  'selected': 'full',
  'focused': 'full',
  'focusable': 'full',
  'editable': 'full',
  'editing': 'full',
  'checked': 'absent',
};

export interface ViewDetailResult {
  view: DisplayItem | null;
}

export interface GetViewScreenshotsResult {
  accepted: boolean;
  totalCount: number;
}

export interface ViewScreenshotEventPayload {
  oid: number;
  task: string;
  base64: string;
  width: number;
  height: number;
  format: string;
  index: number;
  totalCount: number;
}

export interface RawCommandResult {
  ok: boolean;
  command: string;
  content: string;
  contentType: string;
}

export interface HitFramePayload {
  x: number;
  y: number;
  w: number;
  h: number;
}

export interface RuntimeNodeIdentity {
  runtimeId: string;
  className?: string;
  frame?: HitFramePayload;
  accessibilityId?: string;
  text?: string;
}

/** 某一时刻观测到的窗口几何（planning/205）。 */
export interface WindowFrameSample {
  x: number;
  y: number;
  width: number;
  height: number;
  source: string;
  sampledAtMs: number;
}

export interface WindowFrameDelta {
  dx: number;
  dy: number;
  dw: number;
  dh: number;
}

export interface InputCommandResult {
  success: boolean;
  guardPassed?: boolean;
  expected?: RuntimeNodeIdentity;
  got?: RuntimeNodeIdentity;
  backend?: string;
  /** planning/205 — `setWindowGeometry` 的实际达成几何。系统会钳制，所以不假装成功。 */
  achievedFrame?: WindowFrameSample;
  deltaFromRequested?: WindowFrameDelta;
  achievedPreset?: string;
  warnings?: string[];
}

export interface SelectViewResult {
  ok: boolean;
  cleared?: boolean;
  selected?: SelectedViewIdentity;
  error?: string;
}

export interface SelectedViewIdentity {
  runtimeId: string;
  oid: number;
  className: string;
  frame: RectPayload;
}

export interface SetTouchVisualizerResult {
  ok: boolean;
  enabled: boolean;
  mode: string;
}

export interface EventsResult {
  events: Object[];
}

export interface StartLiveViewResult {
  ok: boolean;
  sessionId: string;
  streamBackend?: string;
  codec?: string;
  capabilities?: string[];
}

export interface StopLiveViewResult {
  ok: boolean;
  framesSent: number;
}

export interface OkResult {
  ok: boolean;
}

export interface HitTestAnnotationEntry {
  runtimeId?: string;
  nativeOid?: number;
  // 没有 stablePath（331 §Phase 1）—— 此前声明了但 RequestHandler 从不填，现在三端一致都不报。
  className?: string;
  frame?: HitFramePayload;
  text?: string;
  accessibilityId?: string;
}

export interface HitTestAndHighlightAtPointResult {
  ok: boolean;
  target?: HitTestAnnotationEntry;
  hitStack?: HitTestAnnotationEntry[];
  highlighted: boolean;
  error?: string;
}

export interface PopupShieldConfigPayload {
  pasteboard: boolean;
  permissionPrompts: boolean;
}

export interface PopupShieldResponsePayload {
  ok: boolean;
  config: PopupShieldConfigPayload;
}

export interface WindowSecureBypassResponsePayload {
  ok: boolean;
  enabled: boolean;
}
