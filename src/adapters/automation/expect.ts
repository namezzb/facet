import type { ObservedNode } from '../../contracts/observation.js';
import { LocatorError } from './matching.js';
import { poll, type PollOptions } from './poll.js';
import type { Locator } from './locator.js';

/** expect 可作用的 locator 结构（Locator 实现；测试可用假对象替换）。 */
export interface AssertableLocator {
  resolve(): Promise<ObservedNode>;
  matchAll(): Promise<ObservedNode[]>;
  count(): Promise<number>;
  describe(): string;
}

export class AutomationAssertionError extends Error {
  readonly code = 'E_ASSERTION';
  constructor(message: string) {
    super(message);
    this.name = 'AutomationAssertionError';
  }
}

export type CountExpectation = number | { eq?: number; gte?: number; lte?: number; gt?: number; lt?: number };

function countSatisfied(n: number, exp: CountExpectation): boolean {
  if (typeof exp === 'number') return n === exp;
  if (exp.eq !== undefined && n !== exp.eq) return false;
  if (exp.gte !== undefined && !(n >= exp.gte)) return false;
  if (exp.lte !== undefined && !(n <= exp.lte)) return false;
  if (exp.gt !== undefined && !(n > exp.gt)) return false;
  if (exp.lt !== undefined && !(n < exp.lt)) return false;
  return true;
}

interface ProbeResult { matched: boolean; detail: string }

/**
 * Web-first 风格轮询断言（原 automation/expect.ts）。每个 matcher 在 timeout 内反复
 * 取帧+匹配，满足即通过；支持 `.not` 取反。状态字段未知（null）时判定为未满足，不当真也不当假。
 */
export class LocatorAssertions {
  constructor(private readonly locator: AssertableLocator, private readonly negate = false) {}

  get not(): LocatorAssertions { return new LocatorAssertions(this.locator, !this.negate); }

  private sel(): string { return this.locator.describe(); }

  private async run(probe: () => Promise<ProbeResult>, description: (negated: boolean) => string, options?: PollOptions): Promise<void> {
    await poll<true>(
      async () => {
        const { matched, detail } = await probe();
        const ok = this.negate ? !matched : matched;
        return ok ? { ok: true, value: true } : { ok: false, reason: detail };
      },
      reason => new AutomationAssertionError(`${description(this.negate)}（${reason}）`),
      options,
    );
  }

  private async node(): Promise<ObservedNode | undefined> {
    try { return await this.locator.resolve(); }
    catch (error) {
      if (error instanceof LocatorError && error.code === 'E_LOCATOR_NO_MATCH') return undefined;
      throw error;
    }
  }

  private stateOf(node: ObservedNode | undefined, key: 'enabled' | 'focused' | 'editable'): boolean | null | undefined {
    return node === undefined ? undefined : node.state[key];
  }

  async toBeVisible(options?: PollOptions): Promise<void> {
    await this.run(async () => {
      const node = await this.node();
      return { matched: node !== undefined, detail: node === undefined ? '未命中可见节点' : '' };
    }, neg => `期望 ${this.sel()} ${neg ? '不可见' : '可见'}`, options);
  }

  async toBeHidden(options?: PollOptions): Promise<void> {
    await this.run(async () => {
      const n = await this.locator.matchAll().catch(() => []);
      return { matched: n.length === 0, detail: `仍命中 ${n.length} 个节点` };
    }, neg => `期望 ${this.sel()} ${neg ? '不隐藏' : '隐藏'}`, options);
  }

  private async stateAssertion(key: 'enabled' | 'focused' | 'editable', expected: boolean, label: string, options?: PollOptions): Promise<void> {
    await this.run(async () => {
      const node = await this.node();
      const state = this.stateOf(node, key);
      // null/undefined = 未知：断言判定为未满足，不把未知当真值。
      return { matched: state === expected, detail: node === undefined ? '未命中可见节点' : `${label} 状态未知或为 ${String(state)}` };
    }, neg => `期望 ${this.sel()} ${neg ? '不' : ''}${label}`, options);
  }

  async toBeEnabled(options?: PollOptions): Promise<void> { await this.stateAssertion('enabled', true, '可用', options); }
  async toBeDisabled(options?: PollOptions): Promise<void> { await this.stateAssertion('enabled', false, '不可用', options); }
  async toBeFocused(options?: PollOptions): Promise<void> { await this.stateAssertion('focused', true, '获得焦点', options); }

  private textOf(node: ObservedNode | undefined): string | undefined { return node === undefined ? undefined : node.text ?? undefined; }

  async toHaveText(expected: string | RegExp, options?: PollOptions): Promise<void> {
    const match = (value: string | undefined): boolean => typeof expected === 'string' ? value === expected : value !== undefined && expected.test(value);
    await this.run(async () => {
      const value = this.textOf(await this.node());
      return { matched: match(value), detail: value === undefined ? '未命中可见节点' : `实际文字 ${JSON.stringify(value)}` };
    }, neg => `期望 ${this.sel()} 文字${neg ? '不' : ''}等于 ${String(expected)}`, options);
  }

  async toContainText(fragment: string | RegExp, options?: PollOptions): Promise<void> {
    const match = (value: string | undefined): boolean => value === undefined ? false : typeof fragment === 'string' ? value.includes(fragment) : fragment.test(value);
    await this.run(async () => {
      const value = this.textOf(await this.node());
      return { matched: match(value), detail: value === undefined ? '未命中可见节点' : `实际文字 ${JSON.stringify(value)}` };
    }, neg => `期望 ${this.sel()} 文字${neg ? '不' : ''}包含 ${String(fragment)}`, options);
  }

  async toHaveValue(expected: string | number, options?: PollOptions): Promise<void> {
    await this.run(async () => {
      const node = await this.node();
      const value = node === undefined ? undefined : node.attributes.value;
      return { matched: value === expected, detail: node === undefined ? '未命中可见节点' : `实际值 ${JSON.stringify(value)}` };
    }, neg => `期望 ${this.sel()} 值${neg ? '不' : ''}等于 ${JSON.stringify(expected)}`, options);
  }

  async toHaveCount(exp: CountExpectation, options?: PollOptions): Promise<void> {
    await this.run(async () => {
      const n = await this.locator.count();
      return { matched: countSatisfied(n, exp), detail: `实际数量 ${n}` };
    }, neg => `期望 ${this.sel()} 数量${neg ? '不' : ''}满足 ${JSON.stringify(exp)}`, options);
  }
}

export function expect(locator: AssertableLocator): LocatorAssertions { return new LocatorAssertions(locator); }
