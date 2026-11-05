// Migrated from recording/dir-lock.ts; serialize mutations of the same directory.
const chains = new Map<string, Promise<unknown>>();

export function serializeOnDir<T>(dir: string, task: () => Promise<T>): Promise<T> {
  const previous = chains.get(dir) ?? Promise.resolve();
  const next = previous.then(task, task);
  const settled = next.catch(() => {});
  chains.set(dir, settled);
  void settled.then(() => {
    if (chains.get(dir) === settled) chains.delete(dir);
  });
  return next;
}
