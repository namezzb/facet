export class Params {
  private entries: ParamEntry[] = [];

  static of(key: string, value: Object): Params {
    const p = new Params();
    p.entries.push(new ParamEntry(key, value));
    return p;
  }

  and(key: string, value: Object): Params {
    this.entries.push(new ParamEntry(key, value));
    return this;
  }

  toArray(): ParamEntry[] {
    return this.entries;
  }
}

export class ParamEntry {
  key: string;
  value: Object;

  constructor(key: string, value: Object) {
    this.key = key;
    this.value = value;
  }
}

export interface SDKEvent {
  id: string;
  tag: string;
  timestamp: string;
  params: ParamEntry[];
}

export class EventStore {
  private static instance: EventStore | null = null;
  private nextId: number = 1;
  private events: SDKEvent[] = [];
  private readonly maxEvents: number = 5000;

  static shared(): EventStore {
    if (!EventStore.instance) {
      EventStore.instance = new EventStore();
    }
    return EventStore.instance;
  }

  record(tag: string, params: Params | null = null): void {
    const event: SDKEvent = {
      id: String(this.nextId),
      tag: tag,
      timestamp: new Date().toISOString(),
      params: params ? params.toArray() : [],
    };
    this.nextId++;
    this.events.push(event);
    if (this.events.length > this.maxEvents) {
      this.events.splice(0, this.events.length - this.maxEvents);
    }
  }

  list(sinceEventId: string | undefined = undefined): SDKEvent[] {
    if (sinceEventId === undefined || sinceEventId === null) {
      return this.events.slice();
    }
    const sinceId = parseInt(sinceEventId);
    if (isNaN(sinceId)) {
      return this.events.slice();
    }
    return this.events.filter((e: SDKEvent) => parseInt(e.id) > sinceId);
  }
}
