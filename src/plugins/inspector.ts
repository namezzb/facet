import { createServer, type IncomingMessage, type ServerResponse } from 'node:http';
import { readFile } from 'node:fs/promises';
import { runtimeControl, type PluginContext } from '../runtime/contracts.js';
import type { ToolCatalog } from '../contracts/tools.js';
import type { Reviews } from '../contracts/reviews.js';
import { timingSafeEqual } from 'node:crypto';

export interface InspectorOptions {
  port: number;
  instanceId: string;
  shutdownToken: string;
  onReady(url: string): void;
  onStop(): void;
  /** The example route is injected by the profile, not known to the runtime. */
  readExample(): unknown;
  page?: 'device' | 'review' | 'workbench';
  tools?: ToolCatalog;
  /** Present only for the trusted human review entry; CLI/MCP stay fixed to the agent actor. */
  reviewsService?: Reviews;
  /** Loopback by default. A non-loopback device-host must configure an API token. */
  bind?: string;
  authToken?: string;
}

export function createInspector(options: InspectorOptions): { activate(ctx: PluginContext): Promise<void> } {
  return {
    async activate(ctx) {
      const runtime = ctx.use(runtimeControl);
      let origin = '';
      const json = (res: ServerResponse, code: number, value: unknown) => {
        res.writeHead(code, { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store' });
        res.end(JSON.stringify(value));
      };
      const body = async (req: IncomingMessage): Promise<unknown> => {
        if (!req.headers['content-type']?.startsWith('application/json')) throw new Error('JSON required');
        let text = '';
        for await (const chunk of req) {
          text += String(chunk);
          if (Buffer.byteLength(text) > 4096) throw new Error('Request too large');
        }
        return JSON.parse(text) as unknown;
      };
      const assets: Record<string, [string, string]> = {
        '/': [options.page === 'device' ? 'device.html' : options.page === 'review' ? 'review.html' : options.page === 'workbench' ? 'workbench.html' : 'index.html', 'text/html; charset=utf-8'],
        '/runtime': ['index.html', 'text/html; charset=utf-8'],
        '/app.js': ['app.js', 'text/javascript; charset=utf-8'],
        '/style.css': ['style.css', 'text/css; charset=utf-8'],
        '/device.js': ['device.js', 'text/javascript; charset=utf-8'],
        '/device.css': ['device.css', 'text/css; charset=utf-8'],
        '/review.js': ['review.js', 'text/javascript; charset=utf-8'],
        '/review.css': ['review.css', 'text/css; charset=utf-8'],
        '/workbench.js': ['workbench.js', 'text/javascript; charset=utf-8'],
        '/workbench.css': ['workbench.css', 'text/css; charset=utf-8'],
      };
      const server = createServer((req, res) => {
        res.setHeader('X-Content-Type-Options', 'nosniff');
        res.setHeader('Content-Security-Policy', "default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'");
        void (async () => {
          const requestOrigin = `http://${req.headers.host}`;
          if ((req.headers.origin && req.headers.origin !== requestOrigin)
            || req.headers['sec-fetch-site'] === 'cross-site') return json(res, 403, { error: 'Same-origin access only' });
          const pathname = new URL(req.url ?? '/', requestOrigin).pathname;
          if (pathname.startsWith('/api/') && options.authToken) {
            const supplied = req.headers.authorization?.startsWith('Bearer ') ? req.headers.authorization.slice(7) : req.headers['x-facet-token'];
            const actual = typeof supplied === 'string' ? Buffer.from(supplied) : Buffer.alloc(0);
            const expected = Buffer.from(options.authToken);
            if (actual.length !== expected.length || !timingSafeEqual(actual, expected)) return json(res, 401, { error: 'Invalid device-host token' });
          }
          if (req.method === 'GET' && pathname === '/api/status') {
            return json(res, 200, { ...runtime.snapshot(), instanceId: options.instanceId, pid: process.pid, uptime: process.uptime() });
          }
          if (req.method === 'GET' && pathname === '/api/example') return json(res, 200, { value: options.readExample() ?? null });
          if (req.method === 'GET' && pathname === '/api/tools' && options.tools) return json(res, 200, options.tools.list());
          if (req.method === 'POST' && pathname.startsWith('/api/tools/') && options.tools) {
            const input = await body(req);
            if (!input || typeof input !== 'object' || Array.isArray(input)) return json(res, 400, { error: 'Expected argument object' });
            const abort = new AbortController();
            const closed = () => abort.abort();
            res.once('close', closed);
            try {
              const result = await options.tools.invoke(decodeURIComponent(pathname.slice('/api/tools/'.length)), input as Record<string, unknown>, { signal: AbortSignal.any([ctx.signal, abort.signal]) });
              if (!res.destroyed) json(res, 200, result);
            } finally { res.off('close', closed); }
            return;
          }
          if (req.method === 'POST' && pathname === '/api/review-verify' && options.reviewsService) {
            // The local same-origin page is the trusted human entry; the actor is fixed to user here.
            const input = await body(req) as Record<string, unknown>;
            const id = typeof input.id === 'string' ? input.id : '';
            const evidenceId = typeof input.evidenceId === 'string' ? input.evidenceId : '';
            const note = typeof input.note === 'string' ? input.note.trim() : '';
            const revision = input.revision;
            if (!id || !evidenceId || typeof revision !== 'number' || !Number.isSafeInteger(revision) || revision < 1 || note.length > 8192) {
              return json(res, 400, { error: 'Expected id, evidenceId, revision and optional note' });
            }
            const record = await options.reviewsService.change(id, revision, {
              kind: 'status', status: 'verified',
              verification: { evidenceId, outcome: 'passed', method: 'user-confirmed', note: note || '人工复核通过（本机走查页面）' },
            }, 'user');
            return json(res, 200, record);
          }
          if (req.method === 'POST' && pathname.startsWith('/api/plugins/')) {
            const input = await body(req);
            if (!input || typeof input !== 'object' || !('enabled' in input) || typeof input.enabled !== 'boolean') {
              return json(res, 400, { error: 'enabled must be a boolean' });
            }
            await runtime.setEnabled(decodeURIComponent(pathname.slice('/api/plugins/'.length)), input.enabled);
            return json(res, 200, runtime.snapshot());
          }
          if (req.method === 'POST' && pathname === '/api/shutdown') {
            if (req.headers['x-runtime-token'] !== options.shutdownToken) return json(res, 403, { error: 'Invalid shutdown token' });
            await body(req);
            json(res, 200, { stopping: true });
            setImmediate(options.onStop);
            return;
          }
          const asset = assets[pathname];
          if (req.method === 'GET' && asset) {
            const data = await readFile(new URL(`../../web/${asset[0]}`, import.meta.url));
            res.writeHead(200, { 'Content-Type': asset[1], 'Cache-Control': 'no-store' });
            res.end(data);
            return;
          }
          json(res, 404, { error: 'Not found' });
        })().catch(error => json(res, 400, { error: error instanceof Error ? error.message : String(error) }));
      });
      server.requestTimeout = 5000;
      server.headersTimeout = 5000;
      ctx.effect('inspector HTTP listener', () => () => new Promise<void>((resolve, reject) => {
        if (!server.listening) return resolve();
        server.close(error => error ? reject(error) : resolve());
        server.closeIdleConnections();
      }));
      await new Promise<void>((resolve, reject) => {
        server.once('error', reject);
        const bind = options.bind ?? '127.0.0.1';
        if (!['127.0.0.1', '::1', 'localhost'].includes(bind) && !options.authToken) return reject(new Error('Non-loopback device-host requires --auth-token'));
        server.listen(options.port, bind, () => {
          server.off('error', reject);
          const address = server.address();
          if (!address || typeof address === 'string') return reject(new Error('No TCP address'));
          origin = `http://${bind === '::1' ? '[::1]' : bind}:${address.port}`;
          resolve();
        });
      });
      options.onReady(origin);
    },
  };
}
