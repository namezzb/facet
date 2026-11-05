import type { ServiceRef } from '../runtime/contracts.js';

export const clock: ServiceRef<{ read(): { ticks: number; at: string } }> = { name: 'example.clock' };
export const message: ServiceRef<{ read(): { text: string; ticks: number; at: string } }> = { name: 'example.message' };
