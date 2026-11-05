import { afterEach, expect, it } from 'vitest';
import { createServer } from 'node:net';
import { get } from 'node:http';
import { Runtime } from '../src/runtime/host.js';
import { profile } from '../src/profiles.js';
import { message } from '../src/plugins/example-contracts.js';

let runtime: Runtime | undefined;
afterEach(async () => { await runtime?.stop(); runtime=undefined; });
async function start() {
  let url = '';
  runtime = new Runtime('inspector',profile('inspector',{
    port:0,instanceId:'inspector-test',shutdownToken:'test-secret',
    onReady(value){url=value;},onStop(){},readExample:()=>runtime?.service(message)?.read(),
  }));
  await runtime.start(); return url;
}
it('serves the real UI and controls dependencies through the HTTP plugin', async () => {
  const url = await start();
  expect(await (await fetch(url)).text()).toContain('已装配插件');
  expect((await (await fetch(`${url}/api/status`)).json()).ready).toBe(true);
  const response = await fetch(`${url}/api/plugins/example.clock`,{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({enabled:false})});
  expect(response.status).toBe(200);
  expect((await response.json()).plugins[1].state).toBe('blocked');
  expect((await (await fetch(`${url}/api/example`)).json()).value).toBeNull();
  await runtime!.stop();
  await expect(fetch(url)).rejects.toThrow();
});
it('rejects cross-origin mutation, malformed input and control-surface disable', async () => {
  const url = await start();
  const mutate = (headers:Record<string,string>,body='{}',path='example.clock')=>fetch(`${url}/api/plugins/${path}`,{method:'POST',headers,body});
  expect((await mutate({'Content-Type':'application/json',Origin:'https://other.example'})).status).toBe(403);
  expect((await mutate({'Content-Type':'text/plain'})).status).toBe(400);
  expect((await mutate({'Content-Type':'application/json'},'{')).status).toBe(400);
  expect((await mutate({'Content-Type':'application/json'},'{"enabled":false}','builtin.inspector')).status).toBe(400);
  // Node fetch normalizes Host; exercise the real request header with node:http.
  const status = await new Promise<number | undefined>((resolve,reject) => {
    get(`${url}/api/status`,{headers:{Host:'other.example'}},response=>{response.resume();resolve(response.statusCode);}).on('error',reject);
  });
  expect(status).toBe(403);
  expect((await fetch(`${url}/api/shutdown`,{method:'POST',headers:{'Content-Type':'application/json'},body:'{}'})).status).toBe(403);
});
it('fails cleanly when the listener cannot bind, releasing earlier plugins', async () => {
  const occupied = createServer();
  await new Promise<void>(resolve=>occupied.listen(0,'127.0.0.1',resolve));
  const address=occupied.address();
  if(!address || typeof address==='string') throw new Error('No address');
  try {
    runtime=new Runtime('inspector',profile('inspector',{
      port:address.port,instanceId:'collision',shutdownToken:'test',onReady(){},onStop(){},readExample(){},
    }));
    await expect(runtime.start()).rejects.toThrow('EADDRINUSE');
    expect(runtime.snapshot().plugins.every(p=>p.resources.length===0)).toBe(true);
  } finally { await new Promise<void>(resolve=>occupied.close(()=>resolve())); }
});
