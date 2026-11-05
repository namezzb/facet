import type { ReviewStatus } from '../../contracts/reviews.js';

export const REVIEW_STATUSES: readonly ReviewStatus[] = [
  'open', 'fixed-pending-review', 'verified', 'closed', 'rejected',
];

/**
 * 走查结论的合法流转，供 Core 校验与 Web 菜单共用；同状态更新由调用方按幂等处理。
 * 人工可在自行修复并验证后直接从 open 置 verified，无需补做一次“已改待验”。
 * Agent 的可赋值范围仍由 AGENT_ASSIGNABLE_REVIEW_STATUSES 独立约束。
 */
export const REVIEW_STATUS_TRANSITIONS: Readonly<Record<ReviewStatus, readonly ReviewStatus[]>> = {
  'open': ['fixed-pending-review', 'verified', 'closed', 'rejected'],
  'fixed-pending-review': ['verified', 'rejected', 'closed', 'open'],
  'verified': ['closed', 'open'],
  'closed': ['open'],
  'rejected': ['open'],
};
