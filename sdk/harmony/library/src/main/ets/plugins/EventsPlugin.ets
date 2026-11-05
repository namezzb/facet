import { MessageCodec } from '../transport/MessageCodec';
import { WsRequest, EventsResult } from '../transport/MessageTypes';
import { EventStore } from '../EventStore';
import { FacetBuiltinPlugin } from './BuiltinPlugin';
import { NativeRequestPlugin, NativeRequestRoute } from './NativeRequestPlugins';

export class EventsPlugin {
  definition(): NativeRequestPlugin {
    return new NativeRequestPlugin(FacetBuiltinPlugin.EVENTS, [
      new NativeRequestRoute('getEvents', async (request: WsRequest, rawText: string): Promise<string> => this.handleGetEvents(request.tag, MessageCodec.requestParams(rawText))),
    ]);
  }

  private handleGetEvents(tag: number, params: Record<string, Object>): string {
    const sinceEventId = params['sinceEventId'] as string | undefined;
    const events = EventStore.shared().list(sinceEventId);
    const result: EventsResult = { events: events as Object[] };
    return MessageCodec.encodeResponse(tag, result);
  }
}
