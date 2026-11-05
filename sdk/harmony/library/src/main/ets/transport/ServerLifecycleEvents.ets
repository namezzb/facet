import { EventStore, Params } from '../EventStore';

/**
 * 本地 WebSocket 服务的起停记进 EventStore（`getEvents` 取得到），与 Android / iOS SDK 同一套事件名与字段。
 *
 * 回前台服务没起来时，事后靠这几条判断卡在哪一步：恢复被跳过（认为还在听）、上一次重绑还没完、
 * 所有端口都绑不上，还是监听被关后没有重起。鸿蒙没有 accept 循环，「accept 循环退出」对应监听 socket 被关；
 * API 20 以下关不掉监听，退后台只停 LiveView、端口照旧占着（`suspended` 里 `releasedPort: false`）。
 */
export class ServerLifecycleEvents {
  static readonly LISTENING: string = 'facet.server.listening';
  static readonly BIND_FAILED: string = 'facet.server.bindFailed';
  static readonly ACCEPT_LOOP_EXITED: string = 'facet.server.acceptLoopExited';
  static readonly SUSPENDED: string = 'facet.server.suspended';
  static readonly RESUME: string = 'facet.server.resume';
  static readonly START_SKIPPED: string = 'facet.server.startSkipped';

  static listening(port: number): void {
    EventStore.shared().record(ServerLifecycleEvents.LISTENING, Params.of('port', port));
  }

  static bindFailed(portStart: number, portEnd: number, error: Error): void {
    EventStore.shared().record(ServerLifecycleEvents.BIND_FAILED,
      Params.of('portStart', portStart).and('portEnd', portEnd).and('error', `${error.name}: ${error.message}`));
  }

  /** 监听 socket 被关（退后台或 stop）。`socketClosed` 为 false 表示系统 API 关不掉，只解了 connect 监听。 */
  static acceptLoopExited(port: number, stopped: boolean, socketClosed: boolean, backgrounded: boolean): void {
    EventStore.shared().record(ServerLifecycleEvents.ACCEPT_LOOP_EXITED,
      Params.of('port', port).and('stopped', stopped).and('socketClosed', socketClosed).and('backgrounded', backgrounded));
  }

  /** 退后台。`releasedPort` 为 false 时带上没让出的原因（如 API 20 以下没有 `TCPSocketServer.close()`）。 */
  static suspended(port: number, hadSocket: boolean, releasedPort: boolean, reason: string | null = null): void {
    const params = Params.of('hadSocket', hadSocket).and('releasedPort', releasedPort);
    if (port > 0) params.and('port', port);
    if (reason !== null) params.and('reason', reason);
    EventStore.shared().record(ServerLifecycleEvents.SUSPENDED, params);
  }

  /**
   * 回前台的恢复：`starting` 是真去重绑；`skipped` 是认为服务还在听而没动（带当时的端口）；
   * `alreadyResuming` 是上一次重绑还没完成。
   */
  static resume(action: string, port: number = 0): void {
    const params = Params.of('action', action);
    if (port > 0) params.and('port', port);
    EventStore.shared().record(ServerLifecycleEvents.RESUME, params);
  }

  static startSkipped(reason: string): void {
    EventStore.shared().record(ServerLifecycleEvents.START_SKIPPED, Params.of('reason', reason));
  }
}
