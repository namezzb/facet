import { util } from '@kit.ArkTS';

export class CancellationToken {
  private cancelled: boolean = false;
  private timedOut: boolean = false;
  private handlers: Array<() => void> = [];

  get isCancelled(): boolean {
    return this.cancelled;
  }

  get isTimedOut(): boolean {
    return this.timedOut;
  }

  cancel(timedOut: boolean = false): void {
    if (this.cancelled) return;
    this.cancelled = true;
    this.timedOut = timedOut;
    const callbacks = this.handlers;
    this.handlers = [];
    for (const callback of callbacks) {
      try {
        callback();
      } catch (_) {
        // Cancellation is best effort; one adapter must not block the others.
      }
    }
  }

  onCancel(handler: () => void): void {
    if (this.cancelled) {
      handler();
      return;
    }
    this.handlers.push(handler);
  }
}

export class DevicePluginError extends Error {
  readonly code: string;
  readonly retryable: boolean;

  constructor(code: string, message: string, retryable: boolean = false) {
    super(message);
    this.name = 'DevicePluginError';
    this.code = code;
    this.retryable = retryable;
  }
}

export interface DevicePluginCapability {
  readonly capabilityId: string;
  readonly capabilityVersion: string;
  readonly pluginId: string;
  readonly pluginVersion: string;
  readonly methods: string[];
  readonly events: string[];
  readonly state: string;

  invoke(method: string, payload: Object, cancellation: CancellationToken): Promise<Object>;
}

export interface DevicePluginFactory {
  readonly pluginId: string;
  readonly pluginVersion: string;
  readonly minimumRuntimeVersion: string;

  create(context: DevicePluginContext): DevicePluginCapability[];
}

export interface DeviceCapabilityDiagnostics {
  code: string;
  message: string;
}

export interface DeviceCapabilityDescriptor {
  pluginId: string;
  pluginVersion: string;
  capabilityId: string;
  capabilityVersion: string;
  contractDigest: string;
  methods: string[];
  events: string[];
  state: string;
  diagnostics?: DeviceCapabilityDiagnostics;
}

export interface DeviceCapabilityListResult {
  capabilities: DeviceCapabilityDescriptor[];
}

interface EventSubscription {
  subscriptionId: string;
  capabilityId: string;
  events: string[];
  ownerId: string;
}

interface ActiveInvocation {
  capabilityId: string;
  ownerId: string;
  cancellation: CancellationToken;
}

interface DevicePluginEventPayload {
  capabilityId: string;
  event: string;
  sequence: number;
  sessionId: string;
  payload: Object;
}

type DevicePluginEventSender = (eventName: string, payload: Object) => void;

export class DevicePluginRuntime {
  static readonly RUNTIME_VERSION: string = '1.0.0';

  private static capabilities: Map<string, DevicePluginCapability> = new Map();
  private static activeInvocations: Map<string, ActiveInvocation> = new Map();
  private static registeredPlugins: Set<string> = new Set();
  private static diagnostics: Map<string, DeviceCapabilityDiagnostics> = new Map();
  private static subscriptions: Map<string, EventSubscription> = new Map();
  private static eventSequence: number = 0;
  private static subscriptionSequence: number = 0;
  private static sessionId: string = `harmony:${Date.now()}`;
  private static eventSender?: DevicePluginEventSender;

  static configureEventSender(sender?: DevicePluginEventSender): void {
    DevicePluginRuntime.eventSender = sender;
  }

  static register(capability: DevicePluginCapability): void {
    DevicePluginRuntime.capabilities.set(capability.capabilityId, capability);
  }

  static unregister(capabilityId: string): void {
    DevicePluginRuntime.capabilities.delete(capabilityId);
    for (const requestId of DevicePluginRuntime.activeInvocations.keys()) {
      const invocation = DevicePluginRuntime.activeInvocations.get(requestId);
      if (!invocation || invocation.capabilityId !== capabilityId) continue;
      invocation.cancellation.cancel(false);
      DevicePluginRuntime.activeInvocations.delete(requestId);
    }
    for (const subscriptionId of DevicePluginRuntime.subscriptions.keys()) {
      const subscription = DevicePluginRuntime.subscriptions.get(subscriptionId);
      if (subscription?.capabilityId === capabilityId) {
        DevicePluginRuntime.subscriptions.delete(subscriptionId);
      }
    }
  }

  static registerFactory(factory: DevicePluginFactory): void {
    if (DevicePluginRuntime.registeredPlugins.has(factory.pluginId)) {
      DevicePluginRuntime.diagnostics.set(factory.pluginId, {
        code: 'E_DUPLICATE_PLUGIN',
        message: `Duplicate plugin: ${factory.pluginId}`,
      });
      return;
    }
    if (!DevicePluginRuntime.semverSatisfies(
      DevicePluginRuntime.RUNTIME_VERSION,
      factory.minimumRuntimeVersion,
    )) {
      DevicePluginRuntime.diagnostics.set(factory.pluginId, {
        code: 'E_VERSION_MISMATCH',
        message: `Plugin ${factory.pluginId} requires runtime >= ${factory.minimumRuntimeVersion}, current ${DevicePluginRuntime.RUNTIME_VERSION}`,
      });
      return;
    }

    try {
      const capabilities = factory.create(new DevicePluginContext());
      for (const capability of capabilities) {
        DevicePluginRuntime.register(capability);
      }
      DevicePluginRuntime.registeredPlugins.add(factory.pluginId);
      DevicePluginRuntime.diagnostics.delete(factory.pluginId);
    } catch (e) {
      DevicePluginRuntime.diagnostics.set(factory.pluginId, {
        code: 'E_FACTORY_FAILED',
        message: `Factory ${factory.pluginId} create() failed: ${(e as Error).message}`,
      });
    }
  }

  static capabilityVersion(capabilityId: string): string | undefined {
    return DevicePluginRuntime.capabilities.get(capabilityId)?.capabilityVersion;
  }

  static listCapabilities(): DeviceCapabilityListResult {
    const capabilities: DeviceCapabilityDescriptor[] = [];
    for (const capability of DevicePluginRuntime.capabilities.values()) {
      const descriptor: DeviceCapabilityDescriptor = {
        pluginId: capability.pluginId,
        pluginVersion: capability.pluginVersion,
        capabilityId: capability.capabilityId,
        capabilityVersion: capability.capabilityVersion,
        contractDigest: DevicePluginRuntime.contractDigest(capability.methods, capability.events),
        methods: [...capability.methods],
        events: [...capability.events],
        state: capability.state,
      };
      if (capability.state !== 'ready') {
        const diagnostics = DevicePluginRuntime.diagnostics.get(capability.capabilityId)
          ?? DevicePluginRuntime.diagnostics.get(capability.pluginId);
        if (diagnostics) descriptor.diagnostics = diagnostics;
      }
      capabilities.push(descriptor);
    }
    return { capabilities };
  }

  static async invoke(
    capabilityId: string,
    method: string,
    payload: Object,
    requestId: string = '',
    timeoutMs: number = 0,
    ownerId: string = '',
  ): Promise<Object> {
    const capability = DevicePluginRuntime.capabilities.get(capabilityId);
    if (!capability) {
      throw new DevicePluginError('E_CAPABILITY_NOT_FOUND', `Capability not found: ${capabilityId}`);
    }
    if (capability.state !== 'ready') {
      throw new DevicePluginError(
        'E_DEVICE_PLUGIN_UNAVAILABLE',
        `Capability ${capabilityId} is ${capability.state}`,
        capability.state === 'degraded',
      );
    }
    if (capability.methods.indexOf(method) < 0) {
      throw new DevicePluginError(
        'E_DEVICE_PLUGIN_METHOD_NOT_FOUND',
        `Method ${method} not declared by capability ${capabilityId}`,
      );
    }

    const cancellation = new CancellationToken();
    if (requestId.length > 0) {
      DevicePluginRuntime.activeInvocations.set(requestId, {
        capabilityId,
        ownerId,
        cancellation,
      });
    }
    let timeoutId: number = -1;
    if (timeoutMs > 0) {
      timeoutId = setTimeout(() => cancellation.cancel(true), timeoutMs);
    }

    try {
      const result = await capability.invoke(method, payload, cancellation);
      if (cancellation.isCancelled) {
        throw new DevicePluginError(
          cancellation.isTimedOut ? 'E_TIMEOUT' : 'E_CANCELLED',
          cancellation.isTimedOut
            ? `Invocation timed out: ${requestId}`
            : `Invocation cancelled: ${requestId}`,
          cancellation.isTimedOut,
        );
      }
      return result;
    } finally {
      if (timeoutId >= 0) clearTimeout(timeoutId);
      if (requestId.length > 0 &&
        DevicePluginRuntime.activeInvocations.get(requestId)?.cancellation === cancellation) {
        DevicePluginRuntime.activeInvocations.delete(requestId);
      }
    }
  }

  static cancelInvocation(requestId: string, ownerId: string): void {
    const invocation = DevicePluginRuntime.activeInvocations.get(requestId);
    if (invocation?.ownerId === ownerId) invocation.cancellation.cancel(false);
  }

  static subscribe(capabilityId: string, events: string[], ownerId: string): string {
    const capability = DevicePluginRuntime.capabilities.get(capabilityId);
    if (!capability) {
      throw new DevicePluginError('E_CAPABILITY_NOT_FOUND', `Capability not found: ${capabilityId}`);
    }
    if (capability.state !== 'ready') {
      throw new DevicePluginError('E_DEVICE_PLUGIN_UNAVAILABLE', `Capability ${capabilityId} is ${capability.state}`);
    }
    if (capability.events.length === 0) {
      throw new DevicePluginError(
        'E_DEVICE_PLUGIN_EVENTS_UNSUPPORTED',
        `Capability ${capabilityId} declares no events`,
      );
    }
    const resolvedEvents = events.length === 0 ? [...capability.events] : [...events];
    const invalidEvents = resolvedEvents.filter((event) => capability.events.indexOf(event) < 0);
    if (invalidEvents.length > 0) {
      throw new DevicePluginError(
        'E_DEVICE_PLUGIN_EVENT_NOT_DECLARED',
        `Events [${invalidEvents.join(', ')}] not declared by ${capabilityId}`,
      );
    }

    DevicePluginRuntime.subscriptionSequence += 1;
    const subscriptionId = `sub:${capabilityId}:${Date.now().toString(36)}:${DevicePluginRuntime.subscriptionSequence}`;
    DevicePluginRuntime.subscriptions.set(subscriptionId, {
      subscriptionId,
      capabilityId,
      events: resolvedEvents,
      ownerId,
    });
    return subscriptionId;
  }

  static unsubscribe(subscriptionId: string, ownerId: string): void {
    const subscription = DevicePluginRuntime.subscriptions.get(subscriptionId);
    if (!subscription || subscription.ownerId !== ownerId) return;
    DevicePluginRuntime.subscriptions.delete(subscriptionId);
  }

  static releaseOwner(ownerId: string): void {
    for (const requestId of DevicePluginRuntime.activeInvocations.keys()) {
      const invocation = DevicePluginRuntime.activeInvocations.get(requestId);
      if (!invocation || invocation.ownerId !== ownerId) continue;
      invocation.cancellation.cancel(false);
      DevicePluginRuntime.activeInvocations.delete(requestId);
    }
    for (const subscriptionId of DevicePluginRuntime.subscriptions.keys()) {
      const subscription = DevicePluginRuntime.subscriptions.get(subscriptionId);
      if (subscription?.ownerId === ownerId) {
        DevicePluginRuntime.subscriptions.delete(subscriptionId);
      }
    }
  }

  static emit(capabilityId: string, event: string, payload: Object): void {
    let hasMatchingSubscription = false;
    for (const subscription of DevicePluginRuntime.subscriptions.values()) {
      if (subscription.capabilityId === capabilityId && subscription.events.indexOf(event) >= 0) {
        hasMatchingSubscription = true;
        break;
      }
    }
    if (!hasMatchingSubscription || !DevicePluginRuntime.eventSender) return;

    DevicePluginRuntime.eventSequence += 1;
    const eventPayload: DevicePluginEventPayload = {
      capabilityId,
      event,
      sequence: DevicePluginRuntime.eventSequence,
      sessionId: DevicePluginRuntime.sessionId,
      payload,
    };
    DevicePluginRuntime.eventSender('devicePluginEvent', eventPayload);
  }

  private static semverSatisfies(actual: string, minimum: string): boolean {
    const actualParts = actual.split('.').map((part) => Number.parseInt(part) || 0);
    const minimumParts = minimum.split('.').map((part) => Number.parseInt(part) || 0);
    const length = Math.max(actualParts.length, minimumParts.length);
    for (let index = 0; index < length; index += 1) {
      const actualPart = actualParts[index] ?? 0;
      const minimumPart = minimumParts[index] ?? 0;
      if (actualPart !== minimumPart) return actualPart > minimumPart;
    }
    return true;
  }

  private static contractDigest(methods: string[], events: string[]): string {
    const values = [...methods].sort().concat([...events].sort());
    const input = values.join(',');
    const bytes = new util.TextEncoder().encodeInto(input);
    let high = 0;
    let low = 5381;
    for (let index = 0; index < bytes.byteLength; index += 1) {
      const lowProduct = low * 33 + bytes[index];
      const carry = Math.floor(lowProduct / 0x100000000);
      low = lowProduct >>> 0;
      high = (high * 33 + carry) >>> 0;
    }
    if (high === 0) return low.toString(16);
    return high.toString(16) + low.toString(16).padStart(8, '0');
  }
}

export class DevicePluginContext {
  emit(capabilityId: string, event: string, payload: Object): void {
    DevicePluginRuntime.emit(capabilityId, event, payload);
  }
}
