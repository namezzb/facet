import type { ObservedNode } from '../../contracts/observation.js';

/** Locator 错误：携带候选节点（strict 时是全部命中；no-match 时是空），供调用方展示近因。 */
export class LocatorError extends Error {
  constructor(
    readonly code: string,
    message: string,
    readonly candidates: ObservedNode[] = [],
  ) {
    super(message);
    this.name = 'LocatorError';
  }
}
