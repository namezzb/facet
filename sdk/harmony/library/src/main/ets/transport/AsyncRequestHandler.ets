import { Context } from '@kit.AbilityKit';
import { MessageCodec } from './MessageCodec';
import { WsRequest, GetScreenshotResult, GetViewScreenshotsResult, ViewScreenshotEventPayload, InputCommandResult } from './MessageTypes';
import { ComponentSnapshot } from '../hierarchy/ComponentSnapshot';
import { HierarchyCollector } from '../hierarchy/HierarchyCollector';
import { InputInjector } from '../input/InputInjector';
import { drawTouchVisualizer } from './TouchVisualizerDraw';

type SendFn = (message: string) => void;
type BroadcastEventFn = (eventName: string, data: Object) => void;

export class AsyncRequestHandler {
  private context: Context;
  private broadcastEvent: BroadcastEventFn;

  constructor(context: Context, broadcastEvent: BroadcastEventFn) {
    this.context = context;
    this.broadcastEvent = broadcastEvent;
  }

  /**
   * `inputCommand` 的**唯一**入口 —— `WebSocketServer` 在 `RequestHandler.dispatch` 之前
   * 就把它路由到这里了。设备端触点绘制必须挂在这条路径上：早先它挂在
   * `RequestHandler.handleInputCommand`（那条永远走不到），表现是「配置到了 SDK
   * （getEvents 有 touchVisualizer.updated）却一次都没画」，2026-08-15 真机实测暴露。
   */
  handleInputCommand(send: SendFn, request: WsRequest, rawText: string): void {
    const params = MessageCodec.requestParams(rawText);
    const command = params['command'] as Record<string, Object> | undefined;
    const kind = command?.['kind'] as string ?? 'unknown';
    // 请求级 source（agent / user），缺省按 agent —— 与 iOS/Android 同口径。
    const source = (params['source'] as string) ?? 'agent';
    // 画在注入之后、**无论成败**：用户要看的是「agent 往哪儿点了」，那恰恰是排查
    // 「点了没反应」的关键线索。只在 canDraw 关时才完全不画。
    const draw = (): void => {
      if (command) drawTouchVisualizer(kind, command, source);
    };
    InputInjector.executeAsync(params).then((result: InputCommandResult) => {
      draw();
      send(MessageCodec.encodeResponse(request.tag, result as Object));
    }).catch(() => {
      draw();
      const fail: InputCommandResult = { success: false, backend: 'error' };
      send(MessageCodec.encodeResponse(request.tag, fail as Object));
    });
  }

  handleScreenshot(send: SendFn, request: WsRequest, rawText: string): void {
    const params = MessageCodec.requestParams(rawText);
    const oid = params['oid'] as number | undefined;
    const runtimeId = params['runtimeId'] as string | undefined;

    if (oid !== undefined || runtimeId !== undefined) {
      const item = HierarchyCollector.findItem(oid, runtimeId);
      const componentId = item?.accessibilityIdentifier;
      if (componentId && componentId.length > 0) {
        ComponentSnapshot.captureComponent(componentId).then((result: GetScreenshotResult) => {
          send(MessageCodec.encodeResponse(request.tag, result as Object));
        }).catch(() => {
          ComponentSnapshot.captureWindow(this.context).then((result: GetScreenshotResult) => {
            send(MessageCodec.encodeResponse(request.tag, result as Object));
          });
        });
        return;
      }
    }

    ComponentSnapshot.captureWindow(this.context).then((result: GetScreenshotResult) => {
      send(MessageCodec.encodeResponse(request.tag, result as Object));
    }).catch(() => {
      const fallback: GetScreenshotResult = { base64: '', width: 0, height: 0, format: 'png' };
      send(MessageCodec.encodeResponse(request.tag, fallback as Object));
    });
  }

  handleViewScreenshots(send: SendFn, request: WsRequest, rawText: string): void {
    const params = MessageCodec.requestParams(rawText);
    const oids = params['oids'] as number[] | undefined;
    const tasks = params['tasks'] as string[] | undefined;
    const taskName = (tasks && tasks.length > 0) ? tasks[0] : 'solo';

    if (!oids || oids.length === 0) {
      const result: GetViewScreenshotsResult = { accepted: true, totalCount: 0 };
      send(MessageCodec.encodeResponse(request.tag, result as Object));
      return;
    }

    const totalCount = oids.length;
    const result: GetViewScreenshotsResult = { accepted: true, totalCount: totalCount };
    send(MessageCodec.encodeResponse(request.tag, result as Object));

    for (let i = 0; i < oids.length; i++) {
      const oid = oids[i];
      const index = i;
      const item = HierarchyCollector.findItem(oid, undefined);
      const componentId = item?.accessibilityIdentifier;

      const capturePromise = (componentId && componentId.length > 0)
        ? ComponentSnapshot.captureComponent(componentId)
        : ComponentSnapshot.captureWindow(this.context);

      capturePromise.then((screenshot: GetScreenshotResult) => {
        const payload: ViewScreenshotEventPayload = {
          oid: oid,
          task: taskName,
          base64: screenshot.base64,
          width: screenshot.width,
          height: screenshot.height,
          format: screenshot.format,
          index: index,
          totalCount: totalCount,
        };
        this.broadcastEvent('viewScreenshot', payload as Object);
      }).catch(() => {
        const payload: ViewScreenshotEventPayload = {
          oid: oid,
          task: taskName,
          base64: '',
          width: 0,
          height: 0,
          format: 'png',
          index: index,
          totalCount: totalCount,
        };
        this.broadcastEvent('viewScreenshot', payload as Object);
      });
    }
  }
}
