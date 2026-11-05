import { promptAction, UIContext, ComponentContent } from '@kit.ArkUI';
import { DeviceModel } from './DeviceModel';
import { StableDeviceId } from './StableDeviceId';

export type ConnectionToastMode = 'local' | 'remote';

/** 浮层要显示的东西 —— 全局 @Builder 只能收一个参数，所以打成一个 interface。 */
interface ConnectionPanelParams {
  message: string;
  actionTitle: string;
  onAction: () => void;
}

/**
 * 带操作的浮层停留时长。远长于 `showToast` 的 3s —— 否则按钮来不及点。
 * 与 Android 的 `ConnectionToast.ACTIONABLE_DURATION_MS` 取同一个数，
 * 两端的这条提示是同一件产品行为，时长不该各说各话。
 */
const ACTIONABLE_DURATION_MS = 8_000;

/**
 * 断开入口用**非模态浮层**，不是 `promptAction.showDialog` 那种模态框（planning/242 §1 定）。
 *
 * 断开是设备侧的状态变化，不是用户刚做的动作的结果。用模态框打断当前操作，等于设备
 * 网络抖一下就把焦点抢走；被集成的业务 App 正在跑用例时，这一下足以让用例失败。
 * 浮层给出「已断开 / 已接通 + 断开连接」，页面其余部分保持可读可操作。
 */
@Builder
function connectionPanel(params: ConnectionPanelParams) {
  Column() {
    Text(params.message)
      .fontSize(13)
      .fontColor(Color.White)
      .width('100%')
    Button(params.actionTitle)
      .fontSize(13)
      .fontColor(Color.White)
      .backgroundColor('#D9423D')
      .borderRadius(6)
      .width('100%')
      .height(36)
      .margin({ top: 8 })
      .onClick(() => {
        params.onAction();
      })
  }
  .padding({ left: 14, right: 14, top: 10, bottom: 10 })
  .backgroundColor('#D1000000')
  .borderRadius(10)
  .width('80%')
}

export class ConnectionToast {
  /** 当前挂着的浮层；再来一条先关掉上一条，避免叠罗汉。 */
  private static openContent: ComponentContent<ConnectionPanelParams> | null = null;
  private static dismissTimer: number | null = null;

  /**
   * 宿主注入的两件事：去哪儿弹（UIContext）、点了按钮做什么（断开）。
   *
   * **不能直接 import `Facet`**：`Facet` → `WebSocketServer` → `ConnectionToast`
   * 已经是一条现成的链，再反向 import 就成环。ArkTS 上这个环不是"能跑但难看"——
   * 2026-08-15 在 ALN-AL00（HarmonyOS 6.1）实测，带环的那版 App 冷启三次只活一次，
   * 崩在 `windowStage.loadContent` 之后的 `CallForNapi`；破环后三次全活（同一台机器、
   * 同一份签名、只差这一个 import）。所以这里用注入而不是直接引用。
   */
  private static disconnectHandler: (() => void) | null = null;
  private static uiContextProvider: (() => UIContext | null) | null = null;

  static configure(uiContextProvider: () => UIContext | null, disconnectHandler: () => void): void {
    ConnectionToast.uiContextProvider = uiContextProvider;
    ConnectionToast.disconnectHandler = disconnectHandler;
  }

  /**
   * 该不该给「断开连接」。
   *
   * 只有远程连接**接通时**才给：
   * - 本地连接（USB / 局域网直连）不经 relay，断开无从谈起，给了是死键；
   * - 已断开的提示再给「断开」也多余。
   *
   * 与 Android 的 `shouldOfferDisconnect` 逐条对齐 —— 这是产品行为，不是平台细节。
   */
  static shouldOfferDisconnect(connected: boolean, mode: ConnectionToastMode): boolean {
    return connected && mode === 'remote';
  }

  static show(connected: boolean, mode: ConnectionToastMode, host?: string): void {
    const modeLabel = mode === 'local' ? '本地' : '远程';
    const deviceName = DeviceModel.marketName();
    const stableId = StableDeviceId.getCached();

    let message = `Facet ${modeLabel}连接${connected ? '已接通' : '已断开'}\n设备: ${deviceName}\nID: ${stableId}`;
    if (host) {
      message += `\nServer: ${host}`;
    }

    const onDisconnect = ConnectionToast.disconnectHandler;
    if (onDisconnect && ConnectionToast.shouldOfferDisconnect(connected, mode)) {
      ConnectionToast.showActionable(message, '断开连接', onDisconnect);
      return;
    }
    ConnectionToast.showMessage(message);
  }

  static showRemoteFailure(host?: string): void {
    const deviceName = DeviceModel.marketName();
    const stableId = StableDeviceId.getCached();
    let message = `Facet 远程连接失败\n设备: ${deviceName}\nID: ${stableId}`;
    if (host) {
      message += `\nServer: ${host}`;
    }
    message += '\n请检查网络、企业 VPN 或二维码后重试';

    ConnectionToast.showMessage(message);
  }

  private static showMessage(message: string): void {
    try {
      promptAction.showToast({
        message: message,
        duration: 3000,
      });
    } catch (_) {
      // promptAction may not be available in all contexts
    }
  }

  /**
   * 拿 UIContext —— 从宿主注入的 provider 取，同步返回。
   *
   * 必须同步：浮层要在这一拍就决定"能不能带按钮"，异步拿窗口的话，拿不到时已经
   * 错过了退回纯文本 toast 的时机。
   */
  private static resolveUIContext(): UIContext | null {
    const provider = ConnectionToast.uiContextProvider;
    if (!provider) return null;
    try {
      return provider();
    } catch (_) {
      return null;
    }
  }

  private static showActionable(message: string, actionTitle: string, onAction: () => void): void {
    const uiContext = ConnectionToast.resolveUIContext();
    if (!uiContext) {
      // 没有窗口（App 在后台等）就退回纯文本提示：提示本身不该跟着丢。
      ConnectionToast.showMessage(message);
      return;
    }

    ConnectionToast.dismiss(uiContext);

    const params: ConnectionPanelParams = {
      message: message,
      actionTitle: actionTitle,
      onAction: () => {
        ConnectionToast.dismiss(uiContext);
        onAction();
      },
    };

    /**
     * 必须走 `ComponentContent`，**不能**把 `@Builder` 闭包直接塞进
     * `openCustomDialog({ builder: () => connectionPanel(params) })`。
     *
     * 后者能编过，真机上却会崩：`@Builder` 在 HAR 里被 ArkUI 的弹窗机制回调执行时
     * 没有 view scope，`observeComponentCreation2` 是 undefined ——
     * `TypeError: Cannot read property observeComponentCreation2 of undefined`，
     * 未捕获，进程直接被 `Kill Reason:Js Error` 干掉。**外面的 try/catch 挡不住**，
     * 因为 builder 是在后续的渲染回调里跑的，早已离开这个调用栈。
     * （2026-08-15 ALN-AL00 / HarmonyOS 6.1 实测，冷启动 6 次崩 2 次。）
     *
     * `ComponentContent` 把 uiContext 显式绑进内容对象，builder 就在正确的 view
     * scope 里执行。关闭也改用同一个 content 对象，不再用数字 id。
     */
    try {
      const content: ComponentContent<ConnectionPanelParams> =
        new ComponentContent(uiContext, wrapBuilder(connectionPanel), params);
      uiContext.getPromptAction().openCustomDialog(content, {
        // 这三项合起来才是"非模态"：不铺遮罩、点外面不拦、也不吃掉背后的手势。
        isModal: false,
        showInSubWindow: false,
        autoCancel: false,
        alignment: DialogAlignment.Top,
        offset: { dx: 0, dy: 48 },
      }).then(() => {
        ConnectionToast.openContent = content;
        ConnectionToast.dismissTimer = setTimeout(() => {
          ConnectionToast.dismiss(uiContext);
        }, ACTIONABLE_DURATION_MS);
      }).catch(() => {
        // 打不开就退回纯文本，别让这条提示彻底消失
        ConnectionToast.showMessage(message);
      });
    } catch (_) {
      ConnectionToast.showMessage(message);
    }
  }

  private static dismiss(uiContext: UIContext): void {
    if (ConnectionToast.dismissTimer !== null) {
      clearTimeout(ConnectionToast.dismissTimer);
      ConnectionToast.dismissTimer = null;
    }
    const content = ConnectionToast.openContent;
    if (content === null) return;
    ConnectionToast.openContent = null;
    try {
      uiContext.getPromptAction().closeCustomDialog(content).catch(() => {});
    } catch (_) {
      // 已经被系统关掉（返回键 / 页面切换）就没什么可做的
    }
  }
}
