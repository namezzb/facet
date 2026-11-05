/** Narrow data projections for migrated analysis algorithms; no server/gateway types. */
import type { ViewPaintEvidence } from './paint-evidence.js';
export interface Rect { x: number; y: number; w: number; h: number }
export interface EdgeInsets { top: number; right: number; bottom: number; left: number }
export interface AssociatedDataCategory { name: string; fields?: Record<string, unknown>; ref?: string; scope?: 'self' | 'subtree' }
export interface ViewNode {
  identity: { runtimeId: string; stablePath: string };
  className: string;
  frame: Rect;
  parentRelation?: 'tree' | 'grafted';
  state: { visible?: boolean };
  style: { backgroundColor?: string | number[]; opacity?: number; cornerRadius?: number; border?: { color?: string | number[]; width?: number } };
  textStyle?: { fontWeight?: string; fontSize?: number; textColor?: string | number[]; lineHeight?: number };
  kindData?: { kind: string; tintColor?: string | number[] };
  text?: string;
  paintEvidence?: ViewPaintEvidence;
  synthetic?: boolean;
  contentUnavailable?: boolean;
  debug?: { source?: string; qualifiedClassName?: string; qualifiedClassChain?: string[]; classChain?: string[]; resourceId?: string; hostViewController?: string; qualifiedHostViewController?: string; ivarTraces?: Array<{ hostClassName: string; qualifiedHostClassName?: string; ivarName: string }> };
  associatedData?: AssociatedDataCategory[];
  associatedDataScope?: 'self' | 'subtree';
  children: ViewNode[];
}
export interface Snapshot {
  device: { platform: string };
  rootView?: ViewNode | null;
  windows?: Array<{ isKeyWindow: boolean; frame: Rect; rootRuntimeId?: string }>;
  metadata?: { coordinateUnit?: string; screenScale?: number };
  sharedAssociatedData?: Record<string, Record<string, unknown>>;
}
