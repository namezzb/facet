import { readFileSync } from 'node:fs';
import { runInNewContext } from 'node:vm';
import ts from 'typescript';

/** Execute pure collector code, supplying only device APIs through the test context. */
export function loadArkTs(url, context = {}, cache = new Map()) {
  if (cache.has(url.href)) return cache.get(url.href);
  const exports = {};
  cache.set(url.href, exports);
  const js = ts.transpileModule(readFileSync(url, 'utf8'), { compilerOptions: {
    target: ts.ScriptTarget.ES2022, module: ts.ModuleKind.CommonJS,
  } }).outputText;
  runInNewContext(js, { exports, console, setTimeout, clearTimeout, ...context,
    require: name => {
      if (!name.startsWith('.')) {
        if (Object.hasOwn(context.modules ?? {}, name)) return context.modules[name];
        throw Error(`Device module needs an explicit test seam: ${name}`);
      }
      return loadArkTs(new URL(`${name}.ets`, url), context, cache);
    },
  });
  return exports;
}
