import { execFile, type ChildProcess } from 'node:child_process';
import { FacetError } from '../../contracts/errors.js';

export type PlatformExec = (file: string, args: readonly string[], timeoutMs: number) => Promise<string>;

/** Bounded, owned child processes. Cancellation waits for exit, including HDC's SIGTERM-resistant clients. */
export class PlatformProcesses {
  private readonly pending = new Set<Promise<string>>();
  constructor(private readonly lifetime: AbortSignal) {}

  executor(signal: AbortSignal): PlatformExec {
    return (file, args, timeoutMs) => {
      const combined = AbortSignal.any([this.lifetime, signal, AbortSignal.timeout(timeoutMs)]);
      combined.throwIfAborted();
      if (this.pending.size >= 8) throw new FacetError('E_PLATFORM_BUSY', 'At most eight platform processes may run per plugin');
      const task = new Promise<string>((resolve, reject) => {
        let child: ChildProcess;
        const cancel = () => { child.kill('SIGKILL'); };
        child = execFile(file, [...args], { windowsHide: true, encoding: 'utf8', killSignal: 'SIGKILL', maxBuffer: 4 * 1024 * 1024 }, (error, stdout, stderr) => {
          combined.removeEventListener('abort', cancel);
          if (combined.aborted) { reject(combined.reason); return; }
          if (error) {
            reject(new FacetError(typeof error.code === 'string' ? error.code : 'E_PLATFORM_COMMAND', `${file} ${args.join(' ')} failed`, {
              exitCode: error.code, stderr: stderr.slice(-4096),
            }));
          } else if (/Unable to discover any Simulator runtimes/i.test(stderr)) {
            reject(new FacetError('SIMCTL_NO_RUNTIMES', stderr.trim()));
          } else resolve(stdout);
        });
        combined.addEventListener('abort', cancel, { once: true });
        if (combined.aborted) cancel();
      });
      this.pending.add(task);
      void task.then(() => this.pending.delete(task), () => this.pending.delete(task));
      return task;
    };
  }

  async drain(): Promise<void> { await Promise.allSettled([...this.pending]); }
}
