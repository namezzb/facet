import type { Observation, ObservedNode } from '../../contracts/observation.js';
import type { Action, ActionOutcome } from '../../contracts/actions.js';
import type { PickStrategy, Query, Selector, StateField, TextPattern } from '../../contracts/query.js';
import { LocatorError } from './matching.js';
import { DEFAULT_POLL_INTERVAL_MS, DEFAULT_POLL_TIMEOUT_MS, poll, type PollOptions } from './poll.js';
import type { AutomationStepRunner } from './trace.js';

export interface ScreenContext {
  /** 取一帧快照：live 每次重新捕获；离线绑定固定证据。 */
  snapshot(): Promise<Observation>;
  /** 与运行时同一 Query 契约的求值入口。 */
  find: Query['find'];
  /** 动作后端（live 装配时提供）；离线 Screen 未接动作，调用即明确报错。 */
  act?(selector: Selector, action: Action): Promise<ActionOutcome>;
  step?: AutomationStepRunner;
  defaultTimeout?: number;
  defaultInterval?: number;
}

/** 可见性只按已证明的 localHidden 判定；未知不当作隐藏（与观测契约同口径）。 */
const visible = (node: ObservedNode): boolean => node.state.localHidden !== true;

const text = (value: string | RegExp): TextPattern =>
  typeof value === 'string' ? { kind: 'string', value, exact: false } : { kind: 'regex', source: value.source, flags: value.flags };

export class Screen {
  constructor(private readonly ctx: ScreenContext) {}

  getByTestId(testId: string): Locator { return new Locator(this.ctx, { op: 'match', by: 'testId', value: testId }, `getByTestId(${JSON.stringify(testId)})`); }
  getByRole(role: string, opts?: { name?: string | RegExp }): Locator {
    const expr: Selector = { op: 'match', by: 'role', value: role };
    const pretty = `getByRole(${JSON.stringify(role)}${opts?.name !== undefined ? `, name: ${String(opts.name)})` : ')'}`;
    return new Locator(this.ctx, opts?.name === undefined ? expr : { op: 'filter', base: expr, hasText: text(opts.name) }, pretty);
  }
  getByLabel(label: string | RegExp): Locator { return new Locator(this.ctx, { op: 'match', by: 'label', value: text(label) }, `getByLabel(${String(label)})`); }
  getByPlaceholder(placeholder: string | RegExp): Locator { return new Locator(this.ctx, { op: 'match', by: 'placeholder', value: text(placeholder) }, `getByPlaceholder(${String(placeholder)})`); }
  getByText(value: string | RegExp, opts?: { exact?: boolean }): Locator {
    const pattern: TextPattern = typeof value === 'string'
      ? { kind: 'string', value, exact: opts?.exact === true }
      : { kind: 'regex', source: value.source, flags: value.flags };
    return new Locator(this.ctx, { op: 'match', by: 'text', value: pattern }, `getByText(${String(value)})`);
  }
  getByType(className: string): Locator { return new Locator(this.ctx, { op: 'match', by: 'type', value: className }, `getByType(${JSON.stringify(className)})`); }
}

export interface LocatorFilterOptions {
  hasText?: string | RegExp;
  hasNotText?: string | RegExp;
  has?: Selector;
  hasNot?: Selector;
  state?: Partial<Record<StateField, boolean>>;
}

export class Locator {
  constructor(
    private readonly ctx: ScreenContext,
    private readonly expr: Selector,
    private readonly pretty: string,
  ) {}

  /** 链式构造时逐段累积的描述串，错误文案用它。 */
  describe(): string { return this.pretty; }

  private child(expr: Selector, pretty: string): Locator { return new Locator(this.ctx, expr, pretty); }

  getByTestId(v: string): Locator { return this.descendant({ op: 'match', by: 'testId', value: v }, `getByTestId(${JSON.stringify(v)})`); }
  getByRole(role: string, opts?: { name?: string | RegExp }): Locator {
    const match: Selector = { op: 'match', by: 'role', value: role };
    return this.descendant(opts?.name === undefined ? match : { op: 'filter', base: match, hasText: text(opts.name) }, `getByRole(${JSON.stringify(role)})`);
  }
  getByText(v: string | RegExp, opts?: { exact?: boolean }): Locator {
    const pattern: TextPattern = typeof v === 'string' ? { kind: 'string', value: v, exact: opts?.exact === true } : { kind: 'regex', source: v.source, flags: v.flags };
    return this.descendant({ op: 'match', by: 'text', value: pattern }, `getByText(${String(v)})`);
  }
  getByType(v: string): Locator { return this.descendant({ op: 'match', by: 'type', value: v }, `getByType(${JSON.stringify(v)})`); }
  getByLabel(v: string | RegExp): Locator { return this.descendant({ op: 'match', by: 'label', value: text(v) }, `getByLabel(${String(v)})`); }
  getByPlaceholder(v: string | RegExp): Locator { return this.descendant({ op: 'match', by: 'placeholder', value: text(v) }, `getByPlaceholder(${String(v)})`); }

  private descendant(child: Selector, pretty: string): Locator {
    return this.child({ op: 'descendant', parent: this.expr, child }, `${this.pretty} ${pretty}`);
  }

  filter(opts: LocatorFilterOptions): Locator {
    const base = this.expr;
    return this.child({ op: 'filter', base, ...(opts.hasText !== undefined ? { hasText: text(opts.hasText) } : {}), ...(opts.hasNotText !== undefined ? { hasNotText: text(opts.hasNotText) } : {}), ...(opts.has !== undefined ? { has: opts.has } : {}), ...(opts.hasNot !== undefined ? { hasNot: opts.hasNot } : {}), ...(opts.state !== undefined ? { state: opts.state } : {}) }, `${this.pretty} filter()`);
  }

  and(other: Locator): Locator { return this.child({ op: 'and', items: [this.expr, other.expr] }, `(${this.pretty} and ${other.pretty})`); }
  or(other: Locator): Locator { return this.child({ op: 'or', items: [this.expr, other.expr] }, `(${this.pretty} or ${other.pretty})`); }

  pick(strategy: PickStrategy): Locator { return this.child({ op: 'pick', base: this.expr, strategy }, `${this.pretty} pick(${strategy})`); }
  first(): Locator { return this.child({ op: 'pick', base: this.expr, strategy: 'first' }, `${this.pretty} first()`); }
  last(): Locator { return this.child({ op: 'pick', base: this.expr, strategy: 'last' }, `${this.pretty} last()`); }
  nth(index: number): Locator {
    if (!Number.isSafeInteger(index) || index < 0) throw new LocatorError('E_LOCATOR_ARGS', `nth 下标必须是非负整数：${index}`);
    return this.child({ op: 'index', base: this.expr, index }, `${this.pretty} nth(${index})`);
  }

  private async frame(visibility: 'any' | 'visible'): Promise<ObservedNode[]> {
    const snapshot = await this.ctx.snapshot();
    const { nodes } = this.ctx.find(snapshot, this.expr, { limit: 50000 });
    return visibility === 'visible' ? nodes.filter(visible) : nodes;
  }

  async count(options?: { visibility?: 'any' | 'visible' }): Promise<number> { return (await this.frame(options?.visibility ?? 'visible')).length; }
  async all(options?: { visibility?: 'any' | 'visible' }): Promise<ObservedNode[]> { return this.frame(options?.visibility ?? 'visible'); }

  /** strict 解析：恰好一个可见节点；多于一个抛 E_LOCATOR_STRICT，没有抛 E_LOCATOR_NO_MATCH。 */
  async resolve(): Promise<ObservedNode> {
    const matches = await this.frame('visible');
    if (matches.length === 1) return matches[0]!;
    if (matches.length > 1) {
      const listed = matches.slice(0, 5).map(n => `  ${n.type}${n.text ? ` "${n.text}"` : ''}  ${n.ref}`).join('\n');
      throw new LocatorError('E_LOCATOR_STRICT', `${this.pretty} 命中 ${matches.length} 个（strict）；用 filter/父级/nth 消歧义：\n${listed}`, matches);
    }
    throw new LocatorError('E_LOCATOR_NO_MATCH', `${this.pretty} 未命中可见节点`, []);
  }

  async matchAll(): Promise<ObservedNode[]> { return this.frame('visible'); }

  private pollOpts(options?: PollOptions): PollOptions {
    return { timeout: options?.timeout ?? this.ctx.defaultTimeout ?? DEFAULT_POLL_TIMEOUT_MS, interval: options?.interval ?? this.ctx.defaultInterval ?? DEFAULT_POLL_INTERVAL_MS };
  }

  /** 等到命中唯一可见节点；strict 违规致命不重试，未命中在超时内轮询。 */
  async waitFor(options?: PollOptions): Promise<ObservedNode> {
    const opts = this.pollOpts(options);
    return poll<ObservedNode>(
      async () => {
        try { return { ok: true, value: await this.resolve() }; }
        catch (error) {
          if (error instanceof LocatorError && error.code === 'E_LOCATOR_NO_MATCH') return { ok: false, reason: error.message };
          throw error;
        }
      },
      reason => new LocatorError('E_LOCATOR_NO_MATCH', `${this.pretty} 等待超时: ${reason}`),
      opts,
    );
  }

  /** 等到不再命中任何可见节点（弹层/loading 消失）。 */
  async waitForHidden(options?: PollOptions): Promise<void> {
    await poll<true>(
      async () => {
        const n = (await this.matchAll()).length;
        return n === 0 ? { ok: true, value: true } : { ok: false, reason: `仍命中 ${n} 个节点` };
      },
      reason => new LocatorError('E_LOCATOR_STILL_VISIBLE', `${this.pretty} 等待隐藏超时: ${reason}`),
      this.pollOpts(options),
    );
  }

  private async act(action: Action): Promise<ActionOutcome> {
    if (!this.ctx.act) throw new LocatorError('E_AUTOMATION_NO_BACKEND', `${action.kind} 需要装配动作后端（live SDK 与使用权）；当前 Screen 只读`);
    const title = `${action.kind} ${this.pretty}`;
    if (this.ctx.step) return this.ctx.step.run({ category: 'action', title, selector: this.pretty }, () => this.ctx.act!(this.expr, action));
    return this.ctx.act(this.expr, action);
  }

  tap(): Promise<ActionOutcome> { return this.act({ kind: 'tap' }); }
  doubleTap(): Promise<ActionOutcome> { return this.act({ kind: 'doubleTap' }); }
  longPress(durationMs?: number): Promise<ActionOutcome> { return this.act({ kind: 'longPress', ...(durationMs !== undefined ? { durationMs } : {}) }); }
  fill(value: string): Promise<ActionOutcome> { return this.act({ kind: 'fill', text: value }); }
  clear(): Promise<ActionOutcome> { return this.act({ kind: 'clear' }); }
  swipe(direction: 'up' | 'down' | 'left' | 'right', distance: string, durationMs?: number): Promise<ActionOutcome> {
    return this.act({ kind: 'swipe', direction, distance, ...(durationMs !== undefined ? { durationMs } : {}) });
  }
}
