import { FrameNode, UIContext } from '@kit.ArkUI';

/** JSON objects only: native objects never cross the snapshot boundary. */
export interface AssociatedDataCategory {
  name: string;
  fields?: Object;
  ref?: string;
}

export interface AssociatedDataContribution {
  categories: AssociatedDataCategory[];
  scope: 'self' | 'subtree';
}

/** The oid belongs to this capture. uniqueId belongs to the verified ArkUI node. */
export interface ViewDataNode {
  oid: number;
  uniqueId: number;
  frameNode: FrameNode;
  uiContext: UIContext;
  ancestorOids: number[];
}

export interface ViewDataCaptureSession {
  associatedData(node: ViewDataNode): AssociatedDataContribution | undefined;
  close(): void;
}

export interface FacetViewDataProvider {
  openCapture(context: ViewDataCaptureContext): ViewDataCaptureSession;
}

export class ViewDataCaptureContext {
  readonly sharedData: Record<string, Object> = {};
  private sharedKeys: Map<string, string> = new Map<string, string>();
  private parsedJson: Map<string, Object> = new Map<string, Object>();
  private invalidJson: Set<string> = new Set<string>();
  private finished: boolean = false;
  private nextSharedId: number = 1;
  providerMs: number = 0;
  providerFailures: number = 0;
  associatedNodes: number = 0;
  nativeBindings: number = 0;
  nativeBindingMisses: number = 0;
  invalidJsonCount: number = 0;

  /** Parse each raw payload once per capture, including negative results. */
  parseJson(json: string): Object | undefined {
    if (this.finished || this.invalidJson.has(json)) return undefined;
    const existing = this.parsedJson.get(json);
    if (existing !== undefined) return existing;
    const fields = ViewDataCaptureContext.parseJsonObject(json);
    if (fields === undefined) {
      this.invalidJson.add(json);
      this.invalidJsonCount++;
    } else {
      this.parsedJson.set(json, fields);
    }
    return fields;
  }

  /** Content, rather than a business id alone, identifies a shared payload. */
  shareJson(level: string, json: string): string | undefined {
    if (this.finished) return undefined;
    const identity = level + ':' + json;
    const existing = this.sharedKeys.get(identity);
    if (existing !== undefined) return existing;
    const fields = this.parseJson(json);
    if (fields === undefined) return undefined;
    const key = level + ':' + this.nextSharedId++;
    this.sharedKeys.set(identity, key);
    this.sharedData[key] = fields;
    return key;
  }

  static parseJsonObject(json: string): Object | undefined {
    try {
      const value: Object = JSON.parse(json) as Object;
      if (value !== null && typeof value === 'object' && !Array.isArray(value)) return value;
    } catch (_) {
      // Invalid business JSON does not invalidate the UI hierarchy.
    }
    return undefined;
  }

  finish(): void {
    // The response owns sharedData; only the capture lookup cache is discarded.
    this.sharedKeys.clear();
    this.parsedJson.clear();
    this.invalidJson.clear();
    this.finished = true;
  }
}

/** First matching owner wins, as on Android/iOS; scope is never widened by merging. */
export class ViewDataRegistryCapture {
  private closed: boolean = false;
  readonly context: ViewDataCaptureContext;
  private sessions: ViewDataCaptureSession[];

  constructor(context: ViewDataCaptureContext, sessions: ViewDataCaptureSession[]) {
    this.context = context;
    this.sessions = sessions;
  }

  get enabled(): boolean { return !this.closed && this.sessions.length > 0; }

  query(node: ViewDataNode): AssociatedDataContribution | undefined {
    if (this.closed) return undefined;
    const started = Date.now();
    try {
      for (const session of this.sessions) {
        try {
          const data = session.associatedData(node);
          if (data === undefined || data.categories.length === 0) continue;
          const copy = this.detachContribution(data);
          if (copy !== undefined) {
            this.context.associatedNodes++;
            return copy;
          }
        } catch (error) {
          this.context.providerFailures++;
          console.warn('[FacetSDK] View data provider failed: ' + (error as Error).message);
        }
      }
      return undefined;
    } finally {
      this.context.providerMs += Date.now() - started;
    }
  }

  private detachContribution(data: AssociatedDataContribution): AssociatedDataContribution | undefined {
    if (data.scope !== 'self' && data.scope !== 'subtree') throw new Error('Invalid associated data scope');
    const categories: AssociatedDataCategory[] = [];
    for (const category of data.categories) {
      if (typeof category.name !== 'string' || category.name.length === 0) throw new Error('Missing associated data category name');
      if (category.ref !== undefined) {
        if (category.fields !== undefined || this.context.sharedData[category.ref] === undefined) {
          throw new Error('Unresolved or ambiguous associated data reference');
        }
        categories.push({ name: category.name, ref: category.ref });
      } else if (category.fields !== undefined) {
        const fields = ViewDataCaptureContext.parseJsonObject(JSON.stringify(category.fields));
        if (fields === undefined) throw new Error('Associated data fields must be a JSON object');
        categories.push({ name: category.name, fields: fields });
      } else {
        throw new Error('Associated data category has no fields or reference');
      }
    }
    return categories.length > 0 ? { categories: categories, scope: data.scope } : undefined;
  }

  close(): void {
    if (this.closed) return;
    this.closed = true;
    const started = Date.now();
    for (let i = this.sessions.length - 1; i >= 0; i--) {
      try { this.sessions[i].close(); }
      catch (error) {
        this.context.providerFailures++;
        console.warn('[FacetSDK] View data capture close failed: ' + (error as Error).message);
      }
    }
    this.sessions = [];
    this.context.finish();
    this.context.providerMs += Date.now() - started;
  }
}

const providers: FacetViewDataProvider[] = [];

export class ViewDataProviderRegistry {
  static register(provider: FacetViewDataProvider): void {
    if (providers.indexOf(provider) < 0) providers.push(provider);
  }

  static openCapture(context: ViewDataCaptureContext): ViewDataRegistryCapture {
    const sessions: ViewDataCaptureSession[] = [];
    const started = Date.now();
    for (const provider of providers.slice()) {
      try { sessions.push(provider.openCapture(context)); }
      catch (error) {
        context.providerFailures++;
        console.warn('[FacetSDK] View data capture open failed: ' + (error as Error).message);
      }
    }
    context.providerMs += Date.now() - started;
    return new ViewDataRegistryCapture(context, sessions);
  }
}
