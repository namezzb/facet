import { DisplayItem, InputCommandResult, RuntimeNodeIdentity } from '../transport/MessageTypes';
import { EventStore, Params } from '../EventStore';
import { HierarchyCollector } from '../hierarchy/HierarchyCollector';
import { WindowGeometryHandler } from './WindowGeometryHandler';

interface GuardPoint {
  x: number;
  y: number;
}

export class InputInjector {

  private static readonly STUB_BACKEND: string = 'harmonyos-not-available';

  static execute(params: Record<string, Object>): InputCommandResult {
    const command = params['command'] as Record<string, Object> | undefined;
    if (!command) {
      const fail: InputCommandResult = { success: false, backend: InputInjector.STUB_BACKEND };
      return fail;
    }

    const kind = command['kind'] as string | undefined;
    const kindStr: string = kind ?? 'unknown';

    EventStore.shared().record('facet.input.stub',
      Params.of('kind', kindStr).and('stubbed', true));

    const result: InputCommandResult = {
      success: false,
      backend: InputInjector.STUB_BACKEND,
    };
    return result;
  }

  static executeAsync(params: Record<string, Object>): Promise<InputCommandResult> {
    const command = params['command'] as Record<string, Object> | undefined;
    if (!command) {
      const fail: InputCommandResult = { success: false, backend: InputInjector.STUB_BACKEND };
      return Promise.resolve(fail);
    }

    const kind = command['kind'] as string | undefined;
    const kindStr: string = kind ?? 'unknown';
    const expectedRuntimeId = params['expectedRuntimeId'] as string | undefined;
    const guardPoint = InputInjector.guardPoint(kindStr, command);
    let got: RuntimeNodeIdentity | undefined;
    let guardPassed: boolean | undefined;

    if (expectedRuntimeId && guardPoint) {
      const hits = HierarchyCollector.hitTest(guardPoint.x, guardPoint.y);
      const hitItem = hits.length > 0 ? hits[hits.length - 1] : undefined;
      got = hitItem ? InputInjector.runtimeIdentity(hitItem) : undefined;
      if (!got || got.runtimeId !== expectedRuntimeId) {
        const expectedItem = HierarchyCollector.findItem(undefined, expectedRuntimeId);
        const expected: RuntimeNodeIdentity = expectedItem
          ? InputInjector.runtimeIdentity(expectedItem)
          : { runtimeId: expectedRuntimeId };
        const mismatch: InputCommandResult = {
          success: false,
          guardPassed: false,
          expected: expected,
        };
        if (got) mismatch.got = got;
        return Promise.resolve(mismatch);
      }
      // 走到这里 = 比对通过。**必须如实置 true**：此前只有失败那条置了 `false`，
      // 通过时字段整个缺失，于是上层 `guardUnverified()` 会报 `guardEnforced:false`
      // （"这次没守卫"）—— 反方向的假话。`guardPassed` 只回答守卫过没过，
      // 与派发成没成无关（planning/301 §9.8 在 Android 上踩过同一个坑）。
      guardPassed = true;
    }

    // planning/205：窗口几何走 @ohos.window，不经无障碍通道——它改的是 app 自己的窗口，
    // 不是往别处注入输入。放在无障碍分支之前，避免被 STUB 兜底吞掉。
    if (kindStr === 'setWindowGeometry') {
      return WindowGeometryHandler.execute(command);
    }

    /**
     * **鸿蒙 SDK 内没有手势注入**（planning/256 §1.5 · planning/257）。
     *
     * 早先这里把 tap/doubleTap/longPress/swipe 交给 `AccessibilityGestureInjector`，
     * 那条路把手势发成公共事件，等一个独立的 `AccessibilityExtensionAbility` 接走 ——
     * 而那个扩展从未实现过，于是每次注入都走满 5s 超时，对上却表现成「命令回 ok、
     * 设备上什么都没发生」。它也不会去实现：扩展必须由宿主 App 声明，且一旦启用就是
     * 跨全部 App 的设备级注入能力，越过了 SDK 的权限位置（257 已废弃留档）。
     *
     * 所以这些 kind 现在**如实落到 stub**，与 `setWindowGeometry` 之外的其它 kind 同等待遇。
     * 鸿蒙的输入走设备面（hoscrcpy / hdc-uitest），server 侧的
     * `appSdkInputAvailable` 也已不再宣称 `sdk` 输入。
     */

    // Unsupported kinds fall back to stub
    EventStore.shared().record('facet.input.stub',
      Params.of('kind', kindStr).and('stubbed', true));

    const result: InputCommandResult = {
      success: false,
      backend: InputInjector.STUB_BACKEND,
    };
    if (guardPassed !== undefined) result.guardPassed = guardPassed;
    return Promise.resolve(result);
  }

  private static guardPoint(kind: string, command: Record<string, Object>): GuardPoint | null {
    if (kind === 'tap' || kind === 'doubleTap' || kind === 'longPress') {
      return { x: Number(command['x'] ?? 0), y: Number(command['y'] ?? 0) };
    }
    if (kind === 'swipe') {
      return { x: Number(command['fromX'] ?? 0), y: Number(command['fromY'] ?? 0) };
    }
    return null;
  }

  private static runtimeIdentity(item: DisplayItem): RuntimeNodeIdentity {
    const identity: RuntimeNodeIdentity = {
      runtimeId: `@harmony-${item.oid}`,
      className: item.cls,
      frame: { x: item.frame.x, y: item.frame.y, w: item.frame.width, h: item.frame.height },
    };
    if (item.accessibilityIdentifier && item.accessibilityIdentifier.length > 0) {
      identity.accessibilityId = item.accessibilityIdentifier;
    }
    if (item.text && item.text.length > 0) identity.text = item.text;
    return identity;
  }
}
