import { randomUUID } from 'node:crypto';

/**
 * Automation trace 内核（runner-agnostic，原 automation/trace.ts）。
 * 动作以 stepRunner.run(meta, body) 包裹执行并向 traceSink.emit 事件；不绑定任何测试框架。
 */
export type StepStatus = 'running' | 'passed' | 'failed';

export interface StepMeta {
  category: 'query' | 'assertion' | 'action' | 'wait' | 'custom';
  title: string;
  /** 产生本步骤的 locator 描述（若有）。 */
  selector?: string;
  parentId?: string;
}

export interface AutomationStepEvent {
  id: string;
  category: StepMeta['category'];
  title: string;
  startedAt: string;
  status: StepStatus;
  selector?: string;
  parentId?: string;
  durationMs?: number;
  error?: { code: string; message: string };
}

export interface AutomationTraceSink {
  emit(event: AutomationStepEvent): void;
}

export interface AutomationStepRunner {
  run<T>(meta: StepMeta, body: () => Promise<T>): Promise<T>;
}

/** 内存 trace 收集器；harness 停止时把 manifest 落盘为报告。 */
export class MemoryTraceSink implements AutomationTraceSink {
  private readonly collected: AutomationStepEvent[] = [];
  emit(event: AutomationStepEvent): void { this.collected.push(event); }
  manifest(): { events: AutomationStepEvent[] } { return { events: [...this.collected] }; }
  clear(): void { this.collected.length = 0; }
}

export const NOOP_STEP_RUNNER: AutomationStepRunner = { run: (_meta, body) => body() };

interface TimedRunnerDeps {
  now?: () => number;
  genId?: () => string;
}

/** 计时 step runner：包裹 body 记录时长，向 sink 发 running→passed/failed 事件。 */
export function createTimedStepRunner(sink: AutomationTraceSink, deps: TimedRunnerDeps = {}): AutomationStepRunner {
  const now = deps.now ?? (() => Date.now());
  const genId = deps.genId ?? (() => randomUUID());
  return {
    async run<T>(meta: StepMeta, body: () => Promise<T>): Promise<T> {
      const id = genId();
      const start = now();
      const base = {
        id, category: meta.category, title: meta.title, startedAt: new Date(start).toISOString(),
        ...(meta.selector ? { selector: meta.selector } : {}), ...(meta.parentId ? { parentId: meta.parentId } : {}),
      };
      sink.emit({ ...base, status: 'running' });
      try {
        const result = await body();
        sink.emit({ ...base, status: 'passed', durationMs: now() - start });
        return result;
      } catch (error) {
        sink.emit({
          ...base, status: 'failed', durationMs: now() - start,
          error: { code: (error as { code?: string }).code ?? 'E_UNKNOWN', message: error instanceof Error ? error.message : String(error) },
        });
        throw error;
      }
    },
  };
}
