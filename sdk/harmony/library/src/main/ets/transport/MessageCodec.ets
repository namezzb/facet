import { WsRequest, WsError } from './MessageTypes';

export class MessageCodec {
  static decodeRequest(text: string): WsRequest | null {
    try {
      const obj: Record<string, Object> = JSON.parse(text) as Record<string, Object>;
      if (obj['type'] !== 'request') {
        return null;
      }
      return {
        type: obj['type'] as string,
        method: obj['method'] as string,
        tag: obj['tag'] as number,
        params: obj['params'] as Record<string, Object> | undefined,
      };
    } catch (_) {
      return null;
    }
  }

  static requestParams(text: string): Record<string, Object> {
    try {
      const obj: Record<string, Object> = JSON.parse(text) as Record<string, Object>;
      return (obj['params'] as Record<string, Object>) || {};
    } catch (_) {
      return {};
    }
  }

  static encodeResponse(tag: number, result: Object): string {
    return JSON.stringify({
      type: 'response',
      tag: tag,
      result: result,
    });
  }

  static encodeError(tag: number, code: string, message: string): string {
    const error: WsError = { code, message };
    return JSON.stringify({
      type: 'response',
      tag: tag,
      error: error,
    });
  }

  static encodeEvent(event: string, data: Object): string {
    return JSON.stringify({
      type: 'event',
      event: event,
      data: data,
    });
  }
}
