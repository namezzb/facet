import { MessageCodec } from '../transport/MessageCodec';
import { WsRequest, SelectViewResult, HitTestAndHighlightAtPointResult, HitTestAnnotationEntry, DisplayItem, SelectedViewIdentity } from '../transport/MessageTypes';
import { HierarchyCollector } from '../hierarchy/HierarchyCollector';
import { HighlightOverlay } from '../highlight/HighlightOverlay';
import { FacetBuiltinPlugin } from './BuiltinPlugin';
import { NativeRequestPlugin, NativeRequestRoute } from './NativeRequestPlugins';

export class InspectPlugin {
  definition(): NativeRequestPlugin {
    return new NativeRequestPlugin(FacetBuiltinPlugin.INSPECT, [
      new NativeRequestRoute('selectView', async (request: WsRequest, rawText: string): Promise<string> => this.handleSelectView(request.tag, MessageCodec.requestParams(rawText))),
      new NativeRequestRoute('hitTestAndHighlightAtPoint', async (request: WsRequest, rawText: string): Promise<string> => this.handleHitTestAndHighlightAtPoint(request.tag, MessageCodec.requestParams(rawText))),
    ]);
  }

  private handleSelectView(tag: number, params: Record<string, Object>): string {
    if (params['clear'] === true) {
      HighlightOverlay.clear();
      const cleared: SelectViewResult = { ok: true, cleared: true };
      return MessageCodec.encodeResponse(tag, cleared);
    }

    const oid = params['oid'] as number | undefined;
    const runtimeId = params['runtimeId'] as string | undefined;
    const item = HierarchyCollector.findItem(oid, runtimeId);

    if (!item) {
      const notFound: SelectViewResult = { ok: false, error: 'view not found' };
      return MessageCodec.encodeResponse(tag, notFound);
    }

    const selected: SelectedViewIdentity = {
      // 必须与 hitTestEntry 同格式：少了 source 段，客户端拿 hitTest 的 runtimeId
      // 回调 selectView 后会得到一个对不上的 id，后续 findItem 直接查不到。
      runtimeId: `@harmony${item.source ? '-' + item.source : ''}-${item.oid}`,
      oid: item.oid,
      className: item.cls,
      frame: item.frame,
    };
    const durationMs = (params['durationMs'] as number) ?? 2000;
    HighlightOverlay.show(item.frame, item.oid, '#5B8CFF', durationMs);
    const result: SelectViewResult = { ok: true, selected: selected };
    return MessageCodec.encodeResponse(tag, result);
  }

  private handleHitTestAndHighlightAtPoint(tag: number, params: Record<string, Object>): string {
    const result = this.handleHitTestAndHighlight(params);
    return MessageCodec.encodeResponse(tag, result);
  }

  handleHitTestAndHighlight(params: Record<string, Object>): HitTestAndHighlightAtPointResult {
    const pointObj = params['point'] as Record<string, Object> | undefined;
    if (!pointObj) {
      const err: HitTestAndHighlightAtPointResult = { ok: false, highlighted: false, error: 'missing point' };
      return err;
    }
    const px = Number(pointObj['x'] ?? 0);
    const py = Number(pointObj['y'] ?? 0);

    const hitItems = HierarchyCollector.hitTest(px, py);
    const hitStack = hitItems.map((item: DisplayItem): HitTestAnnotationEntry => this.hitTestEntry(item));
    const deepest = hitItems.length > 0 ? hitItems[hitItems.length - 1] : null;

    if (!deepest) {
      const miss: HitTestAndHighlightAtPointResult = { ok: true, highlighted: false, hitStack: hitStack };
      return miss;
    }

    const d = deepest as DisplayItem;
    const target = this.hitTestEntry(d);

    const highlightParams = params['highlight'] as Record<string, Object> | undefined;
    const colorHex = (highlightParams?.['color'] as string) ?? '#5B8CFF';
    const hlDuration = (highlightParams?.['durationMs'] as number) ?? 900;
    HighlightOverlay.show(d.frame, d.oid, colorHex, hlDuration);

    const result: HitTestAndHighlightAtPointResult = {
      ok: true,
      target: target,
      hitStack: hitStack,
      highlighted: true,
    };
    return result;
  }

  private hitTestEntry(item: DisplayItem): HitTestAnnotationEntry {
    const entry: HitTestAnnotationEntry = {
      runtimeId: `@harmony${item.source ? '-' + item.source : ''}-${item.oid}`,
      nativeOid: item.oid,
      className: item.cls,
      frame: { x: item.frame.x, y: item.frame.y, w: item.frame.width, h: item.frame.height },
    };
    if (item.text && item.text.length > 0) entry.text = item.text;
    if (item.accessibilityIdentifier && item.accessibilityIdentifier.length > 0) {
      entry.accessibilityId = item.accessibilityIdentifier;
    }
    return entry;
  }
}
