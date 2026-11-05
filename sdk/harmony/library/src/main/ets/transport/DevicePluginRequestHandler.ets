import {
  DevicePluginError,
  DevicePluginRuntime,
} from '../DevicePluginRuntime';
import { MessageCodec } from './MessageCodec';
import { WsRequest } from './MessageTypes';

interface InvokeRequestPayload {
  requestId?: string;
  capabilityId?: string;
  method?: string;
  payload?: Object;
  timeoutMs?: number;
}

interface SubscribeRequestPayload {
  capabilityId?: string;
  events?: string[];
}

interface UnsubscribeRequestPayload {
  subscriptionId?: string;
}

interface CancelRequestPayload {
  requestId?: string;
}

interface DevicePluginRpcError {
  code: string;
  message: string;
  retryable: boolean;
}

interface DevicePluginInvokeResponse {
  requestId: string;
  capabilityId: string;
  capabilityVersion: string;
  ok: boolean;
  result?: Object;
  error?: DevicePluginRpcError;
}

interface DevicePluginSubscribeResponse {
  subscriptionId?: string;
  error?: DevicePluginRpcError;
}

interface OkResponse {
  ok: boolean;
}

class EmptyDevicePluginPayload {
}

export class DevicePluginRequestHandler {
  static supports(method: string): boolean {
    return method === 'devicePluginListCapabilities'
      || method === 'devicePluginInvoke'
      || method === 'devicePluginCancel'
      || method === 'devicePluginSubscribe'
      || method === 'devicePluginUnsubscribe';
  }

  static async handle(request: WsRequest, rawText: string, ownerId: string): Promise<string> {
    const params = MessageCodec.requestParams(rawText);
    switch (request.method) {
      case 'devicePluginListCapabilities':
        return MessageCodec.encodeResponse(request.tag, DevicePluginRuntime.listCapabilities());
      case 'devicePluginInvoke':
        return await DevicePluginRequestHandler.handleInvoke(request.tag, params as InvokeRequestPayload, ownerId);
      case 'devicePluginCancel':
        return DevicePluginRequestHandler.handleCancel(request.tag, params as CancelRequestPayload, ownerId);
      case 'devicePluginSubscribe':
        return DevicePluginRequestHandler.handleSubscribe(request.tag, params as SubscribeRequestPayload, ownerId);
      case 'devicePluginUnsubscribe':
        return DevicePluginRequestHandler.handleUnsubscribe(request.tag, params as UnsubscribeRequestPayload, ownerId);
      default:
        return MessageCodec.encodeError(request.tag, 'E_UNKNOWN_METHOD', `unknown method: ${request.method}`);
    }
  }

  private static async handleInvoke(tag: number, params: InvokeRequestPayload, ownerId: string): Promise<string> {
    const requestId = params.requestId ?? '';
    const capabilityId = params.capabilityId ?? '';
    const method = params.method ?? '';
    const capabilityVersion = DevicePluginRuntime.capabilityVersion(capabilityId) ?? '';
    if (requestId.length === 0 || capabilityId.length === 0 || method.length === 0) {
      const response: DevicePluginInvokeResponse = {
        requestId,
        capabilityId,
        capabilityVersion,
        ok: false,
        error: {
          code: 'E_INVALID_PARAMS',
          message: 'devicePluginInvoke requires requestId, capabilityId and method',
          retryable: false,
        },
      };
      return MessageCodec.encodeResponse(tag, response);
    }

    try {
      const result = await DevicePluginRuntime.invoke(
        capabilityId,
        method,
        params.payload ?? new EmptyDevicePluginPayload(),
        requestId,
        params.timeoutMs ?? 0,
        ownerId,
      );
      const response: DevicePluginInvokeResponse = {
        requestId,
        capabilityId,
        capabilityVersion: DevicePluginRuntime.capabilityVersion(capabilityId) ?? capabilityVersion,
        ok: true,
        result,
      };
      return MessageCodec.encodeResponse(tag, response);
    } catch (e) {
      const error = DevicePluginRequestHandler.normalizeError(e as Error);
      const response: DevicePluginInvokeResponse = {
        requestId,
        capabilityId,
        capabilityVersion: DevicePluginRuntime.capabilityVersion(capabilityId) ?? capabilityVersion,
        ok: false,
        error,
      };
      return MessageCodec.encodeResponse(tag, response);
    }
  }

  private static handleCancel(tag: number, params: CancelRequestPayload, ownerId: string): string {
    const requestId = params.requestId ?? '';
    if (requestId.length === 0) {
      return MessageCodec.encodeError(tag, 'E_INVALID_PARAMS', 'devicePluginCancel requires requestId');
    }
    DevicePluginRuntime.cancelInvocation(requestId, ownerId);
    const response: OkResponse = { ok: true };
    return MessageCodec.encodeResponse(tag, response);
  }

  private static handleSubscribe(tag: number, params: SubscribeRequestPayload, ownerId: string): string {
    const capabilityId = params.capabilityId ?? '';
    if (capabilityId.length === 0) {
      return MessageCodec.encodeError(tag, 'E_INVALID_PARAMS', 'devicePluginSubscribe requires capabilityId');
    }
    try {
      const response: DevicePluginSubscribeResponse = {
        subscriptionId: DevicePluginRuntime.subscribe(capabilityId, params.events ?? [], ownerId),
      };
      return MessageCodec.encodeResponse(tag, response);
    } catch (e) {
      const response: DevicePluginSubscribeResponse = {
        error: DevicePluginRequestHandler.normalizeError(e as Error),
      };
      return MessageCodec.encodeResponse(tag, response);
    }
  }

  private static handleUnsubscribe(tag: number, params: UnsubscribeRequestPayload, ownerId: string): string {
    const subscriptionId = params.subscriptionId ?? '';
    if (subscriptionId.length === 0) {
      return MessageCodec.encodeError(tag, 'E_INVALID_PARAMS', 'devicePluginUnsubscribe requires subscriptionId');
    }
    DevicePluginRuntime.unsubscribe(subscriptionId, ownerId);
    const response: OkResponse = { ok: true };
    return MessageCodec.encodeResponse(tag, response);
  }

  private static normalizeError(value: Error): DevicePluginRpcError {
    if (value instanceof DevicePluginError) {
      return {
        code: value.code,
        message: value.message,
        retryable: value.retryable,
      };
    }
    return {
      code: 'E_DEVICE_PLUGIN_INVOKE_FAILED',
      message: value.message ?? String(value),
      retryable: true,
    };
  }
}
