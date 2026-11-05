import { spawn } from 'node:child_process';
import { StringDecoder } from 'node:string_decoder';
import type { LogCaptureResult } from '../../contracts/logs.js';

/** Owned foreground process, bounded UTF-8 line splitting; always await close after cancellation. */
export async function collectLines(file: string, args: string[], options: {
  signal: AbortSignal; durationMs: number; maxRawBytes: number;
  line(text: string, stream: 'stdout' | 'stderr'): boolean;
}): Promise<{ reason: LogCaptureResult['reason']; rawBytes: number; exitCode: number | null; signal: string | null; error?: string }> {
  options.signal.throwIfAborted();
  return new Promise(resolve => {
    const child = spawn(file, args, { stdio: ['ignore', 'pipe', 'pipe'], windowsHide: true });
    let reason: LogCaptureResult['reason'] | undefined; let rawBytes = 0; let error: string | undefined; let closed = false;
    let escalation: ReturnType<typeof setTimeout> | undefined;
    const stop = (why: LogCaptureResult['reason']) => {
      if (reason) return;
      reason = why; if (closed) return; child.kill('SIGTERM');
      escalation = setTimeout(() => { child.kill('SIGKILL'); }, 500);
    };
    const cancelled = () => stop('cancelled');
    const deadline = setTimeout(() => stop('duration'), options.durationMs);
    options.signal.addEventListener('abort', cancelled, { once: true });
    if (options.signal.aborted) cancelled();
    const pipes = (['stdout', 'stderr'] as const).map(stream => {
      const decoder = new StringDecoder('utf8'); let pending = '';
      const emit = (line: string) => {
        try { if (!reason && !options.line(line.replace(/\r$/, ''), stream)) stop('budget'); }
        catch (e) { error = e instanceof Error ? e.message : String(e); stop('error'); }
      };
      child[stream].on('data', (chunk: Buffer) => {
        rawBytes += chunk.byteLength;
        if (reason) return;
        if (rawBytes > options.maxRawBytes) { stop('budget'); return; }
        pending += decoder.write(chunk);
        let next: number;
        while (!reason && (next = pending.indexOf('\n')) >= 0) {
          const line = pending.slice(0, next); pending = pending.slice(next + 1);
          if (Buffer.byteLength(line) > 64 * 1024) { stop('budget'); break; }
          emit(line);
        }
        if (Buffer.byteLength(pending) > 64 * 1024) stop('budget');
      });
      return () => { if (!reason) { pending += decoder.end(); if (pending) emit(pending); } };
    });
    child.once('error', e => { error = e.message; reason = 'error'; });
    child.once('close', (code, signal) => {
      closed = true;
      clearTimeout(deadline); if (escalation) clearTimeout(escalation);
      options.signal.removeEventListener('abort', cancelled);
      pipes.forEach(flush => flush());
      resolve({ reason: reason ?? (code === 0 ? 'exit' : 'error'), rawBytes, exitCode: code, signal, ...(error ? { error } : {}) });
    });
  });
}
