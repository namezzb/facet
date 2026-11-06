import { randomUUID } from 'node:crypto';
import { mkdir, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { Runtime } from '../runtime/host.js';
import { agentProfile } from '../profiles.js';
import { authority, authorityTarget, type LeaseGrant, type TaskProof } from '../contracts/authority.js';
import { evidence } from '../contracts/evidence.js';
import { observations, type Observations } from '../contracts/observation.js';
import { query } from '../contracts/query.js';
import { actions } from '../contracts/actions.js';
import { Screen, type ScreenContext } from '../adapters/automation/locator.js';
import { MemoryTraceSink, createTimedStepRunner, type AutomationStepRunner, type StepMeta } from '../adapters/automation/trace.js';

export { expect, type AssertableLocator, type CountExpectation } from '../adapters/automation/expect.js';
export { LocatorError } from '../adapters/automation/matching.js';
export { Screen, Locator } from '../adapters/automation/locator.js';
export { DEFAULT_POLL_TIMEOUT_MS, DEFAULT_POLL_INTERVAL_MS, type PollOptions } from '../adapters/automation/poll.js';

export interface FacetHarnessOptions {
  /** 证据目录；trace 报告写入其下 `automation/` 子目录（证据存储只认 UUID 子目录，不受干扰）。 */
  directory: string;
  /** 提供 SDK URL 时为 live 装配：每次查询重新捕获，并接通动作与使用权。 */
  sdkUrl?: string;
  expectedApp?: string;
  authorityDirectory?: string;
  /** 任务标签；live 模式创建任务时使用。 */
  label?: string;
  /** Locator/断言的默认等待毫秒。 */
  timeoutMs?: number;
  intervalMs?: number;
}

export interface FacetHarness {
  /** live 捕获 Screen；未配置 SDK 时明确抛错，不退回离线。 */
  screen(): Screen;
  /** 绑定固定证据的离线 Screen：断言与查询可用，动作明确报无后端。 */
  evidenceScreen(id: string): Screen;
  /** 用例内自定义步骤；进入 trace 报告。 */
  step<T>(meta: StepMeta, body: () => Promise<T>): Promise<T>;
  /** 当前 trace manifest（按发出顺序）。 */
  trace(): { events: ReturnType<MemoryTraceSink['manifest']>['events'] };
  /** 失败现场：新采一帧层级并导出自包含证据 ZIP。离线 harness 返回 undefined。 */
  failureArtifact(outputDirectory: string, title: string): Promise<string | undefined>;
  stop(): Promise<{ tracePath?: string }>;
}

/** Vitest / 任意 runner 通用的 Facet 测试 harness：启动同一套插件装配，测试作者只面对 Screen/expect。 */
export async function createFacetHarness(options: FacetHarnessOptions): Promise<FacetHarness> {
  const runtime = new Runtime(options.sdkUrl ? 'local-agent' : 'offline-agent', agentProfile({
    directory: options.directory,
    ...(options.sdkUrl ? { sdkUrl: options.sdkUrl } : {}),
    ...(options.expectedApp ? { expectedApp: options.expectedApp } : {}),
    ...(options.authorityDirectory ? { authorityDirectory: options.authorityDirectory } : {}),
  }));
  await runtime.start();
  const store = runtime.service(evidence)!;
  const queries = runtime.service(query)!;
  const sink = new MemoryTraceSink();
  const stepRunner: AutomationStepRunner = createTimedStepRunner(sink);
  const defaults = { ...(options.timeoutMs !== undefined ? { defaultTimeout: options.timeoutMs } : {}), ...(options.intervalMs !== undefined ? { defaultInterval: options.intervalMs } : {}) };

  const offlineContext = (id: string): ScreenContext => ({
    ...defaults,
    step: stepRunner,
    snapshot: async () => (await store.load(id)).snapshot,
    find: (snapshot, selector, opts) => queries.find(snapshot, selector, opts),
  });

  let liveContext: ScreenContext | undefined;
  let liveObserve: Observations | undefined;
  let task: TaskProof | undefined;
  let lease: LeaseGrant | undefined;
  let sessionId: string | undefined;

  if (options.sdkUrl) {
    const observe = runtime.service(observations);
    const acts = runtime.service(actions);
    const auth = runtime.service(authority);
    if (!observe || !acts || !auth) throw new Error('live harness requires observations/actions/authority services');
    liveObserve = observe;
    const context: ScreenContext = {
      ...defaults,
      step: stepRunner,
      snapshot: async () => {
        const snapshot = await observe.capture({});
        sessionId = snapshot.sessionId;
        return snapshot;
      },
      find: (snapshot, selector, opts) => queries.find(snapshot, selector, opts),
      act: async (selector, action) => {
        if (!sessionId) throw new Error('live action requires a captured session; query once before acting');
        task ??= (await auth.createTask(options.label ?? 'facet-automation', 3600)).proof;
        if (lease) {
          if (lease.expiresAt - Date.now() >= 30_000) return acts.perform({ requestId: randomUUID(), task, lease, sessionId, selector, action });
          lease = await auth.renew(task, lease, 300);
          return acts.perform({ requestId: randomUUID(), task, lease, sessionId, selector, action });
        }
        const snapshot = await observe.capture({});
        sessionId = snapshot.sessionId;
        const target = authorityTarget(snapshot.identity);
        const claim = await auth.claim(task, [target], { ttlSeconds: 300, waitSeconds: 10 });
        if (claim.status === 'queued') throw new Error(`device lease queued at position ${claim.position}; retry later`);
        lease = claim.lease;
        return acts.perform({ requestId: randomUUID(), task, lease, sessionId, selector, action });
      },
    };
    liveContext = context;
  }

  const writeTraceReport = async (): Promise<string | undefined> => {
    const manifest = sink.manifest();
    if (!manifest.events.length) return undefined;
    const dir = join(options.directory, 'automation');
    await mkdir(dir, { recursive: true });
    const path = join(dir, `trace-${new Date().toISOString().replace(/[:.]/g, '-')}.json`);
    await writeFile(path, JSON.stringify({ version: 1, generatedAt: new Date().toISOString(), ...manifest }, null, 2));
    return path;
  };

  return {
    screen: () => {
      if (!liveContext) throw new Error('live screen requires sdkUrl; use evidenceScreen(id) for offline assertions');
      return new Screen(liveContext);
    },
    evidenceScreen: (id: string) => new Screen(offlineContext(id)),
    step: (meta, body) => stepRunner.run(meta, body),
    trace: () => sink.manifest(),
    failureArtifact: async (outputDirectory, title) => {
      if (!liveObserve) return undefined;
      const snapshot = await liveObserve.capture({ mode: 'full' });
      const saved = await store.save(snapshot, [], { title: `失败现场 · ${title}`, pinned: true });
      const safe = title.replace(/[^A-Za-z0-9._-]+/g, '-').replace(/^-+|-+$/g, '').slice(0, 80) || 'failure';
      await mkdir(outputDirectory, { recursive: true }); const path = join(outputDirectory, `${safe}-${saved.id.slice(0, 8)}.zip`);
      await writeFile(path, await store.export(saved.id)); return path;
    },
    stop: async () => {
      const report = await writeTraceReport().catch(() => undefined);
      try {
        if (task && lease && runtime.service(authority)) await runtime.service(authority)!.release(task, lease).catch(() => undefined);
        if (task && runtime.service(authority)) await runtime.service(authority)!.closeTask(task).catch(() => undefined);
      } finally {
        await runtime.stop();
      }
      if (report) process.stdout.write(`facet automation trace: ${report}\n`);
      return report ? { tracePath: report } : {};
    },
  };
}
