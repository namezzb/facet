import { fork, spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { closeSync, openSync } from 'node:fs';
import { mkdir, readFile, readdir, rm, writeFile, open } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import { join } from 'node:path';
import { parseArgs } from 'node:util';

const root = fileURLToPath(new URL('../', import.meta.url));
const packageRoot = fileURLToPath(new URL('../', import.meta.url));
const run = join(root, '.run');
const statePath = join(run, 'facet.json');
const logPath = join(run, 'facet.log');
const lockPath = join(run, 'facet.lock');
const { values } = parseArgs({ options: { status:{type:'boolean'}, stop:{type:'boolean'}, restart:{type:'boolean'}, port:{type:'string'}, profile:{type:'string'}, 'sdk-url':{type:'string'}, 'data-dir':{type:'string'}, app:{type:'string'}, 'authority-dir':{type:'string'} } });
const pause = ms => new Promise(resolve => setTimeout(resolve, ms));
const read = async () => { try { return JSON.parse(await readFile(statePath,'utf8')); } catch { return null; } };
async function alive(state) {
  if (!state || !/^http:\/\/127\.0\.0\.1:\d+$/.test(state.url)) return false;
  try {
    const response = await fetch(`${state.url}/api/status`, {signal:AbortSignal.timeout(1000)});
    const data = await response.json();
    return response.ok && data.instanceId === state.instanceId && data.pid === state.pid;
  } catch { return false; }
}
async function stop(state) {
  if (await alive(state)) {
    const response = await fetch(`${state.url}/api/shutdown`, {
      method:'POST', headers:{'Content-Type':'application/json','X-Runtime-Token':state.shutdownToken}, body:'{}', signal:AbortSignal.timeout(3000),
    });
    if (!response.ok) throw new Error('Runtime rejected shutdown');
    for (let i=0;i<50;i++) { if (!await alive(state)) break; await pause(100); }
    if (await alive(state)) throw new Error('Runtime is still draining; inspect .run/facet.log');
  }
  if ((await read())?.instanceId === state?.instanceId) await rm(statePath,{force:true});
}
async function fingerprint() {
  const hash = createHash('sha256');
  const visit = async path => {
    for (const entry of (await readdir(path,{withFileTypes:true})).sort((a,b)=>a.name.localeCompare(b.name))) {
      const file = join(path,entry.name);
      if (entry.isDirectory()) await visit(file);
      else { hash.update(file); hash.update(await readFile(file)); }
    }
  };
  await visit(join(packageRoot,'src')); await visit(join(packageRoot,'web'));
  hash.update(await readFile(join(packageRoot,'package.json')));
  hash.update(await readFile(join(packageRoot,'tsconfig.json')));
  return hash.digest('hex');
}

await mkdir(run,{recursive:true});
if (values.status) {
  const state = await read();
  if (await alive(state)) console.log(`Server: ${state.url}`);
  else console.log('Facet: stopped');
} else {
  let lock;
  try { lock = await open(lockPath,'wx',0o600); }
  catch {
    const pid = Number(await readFile(lockPath,'utf8').catch(()=>''));
    let live = true;
    try { if (pid>0) process.kill(pid,0); } catch (error) { if (error.code==='ESRCH') live=false; }
    if (live) throw new Error('Another Facet start/stop operation holds .run/facet.lock');
    await rm(lockPath,{force:true}); lock = await open(lockPath,'wx',0o600);
  }
  try {
    await lock.writeFile(String(process.pid));
    const state = await read();
    if (values.stop) { await stop(state); console.log('Facet: stopped'); }
    else {
      const launch = { ...(state?.launch ?? { port: '49191', profile: 'inspector' }) };
      for (const key of ['port', 'profile', 'sdk-url', 'data-dir', 'app', 'authority-dir']) if (values[key] !== undefined) launch[key] = values[key];
      const hash = await fingerprint();
      const running = await alive(state);
      if (running && !values.restart && state.hash===hash && JSON.stringify(state.launch) === JSON.stringify(launch)) {
        console.log(`Server: ${state.url}`);
      } else {
        if (running) await stop(state);
        const build = spawnSync(process.execPath,[join(root,'node_modules/typescript/bin/tsc'),'-p',join(packageRoot,'tsconfig.json')],{stdio:'inherit'});
        if (build.status!==0) throw new Error('Facet build failed');
        const fd = openSync(logPath,'a',0o600);
        const child = fork(join(packageRoot,'dist/main.js'),Object.entries(launch).flatMap(([key, value]) => [`--${key}`, value]),{cwd:packageRoot,detached:true,stdio:['ignore',fd,fd,'ipc']});
        closeSync(fd);
        try {
          const ready = await new Promise((resolve,reject)=>{
            const timeout = setTimeout(()=>reject(new Error('Facet startup timed out')),10000);
            child.once('message',message=>{clearTimeout(timeout);resolve(message);});
            child.once('error',error=>{clearTimeout(timeout);reject(error);});
            child.once('exit',code=>{clearTimeout(timeout);reject(new Error(`Facet exited (${code}); see ${logPath}`));});
          });
          if (!await alive(ready)) throw new Error('Facet readiness check failed');
          await writeFile(statePath,JSON.stringify({...ready,hash,launch}),{mode:0o600});
          console.log(`Server: ${ready.url}`);
          child.disconnect(); child.unref();
        } catch (error) { child.kill('SIGTERM'); throw error; }
      }
    }
  } finally { await lock.close(); await rm(lockPath,{force:true}); }
}
