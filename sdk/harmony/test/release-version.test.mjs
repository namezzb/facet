import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import releaseVersion from '../library/release-version.cjs';

for (const version of ['1.0.26', '1.0.26-SNAPSHOT']) {
  test(`packages the exact ${version} without changing dependencies`, () => {
    const directory = mkdtempSync(join(tmpdir(), 'facet-release-version-'));
    try {
      const original = { name: '@facet/sdk', version: '1.0.12', dependencies: { other: '1.0.1-SNAPSHOT.123' } };
      const file = join(directory, 'oh-package.json5');
      writeFileSync(file, JSON.stringify(original));
      let task;
      releaseVersion.releaseVersionPlugin(version).apply({ registerTask(value) { task = value; } });
      assert.deepEqual(task.postDependencies, ['default@PreBuild']);
      task.run({ modulePath: directory });
      assert.deepEqual(JSON.parse(readFileSync(file, 'utf8')), { ...original, version });
      task.run({ modulePath: directory });
      assert.deepEqual(JSON.parse(readFileSync(file, 'utf8')), { ...original, version });
    } finally {
      rmSync(directory, { recursive: true, force: true });
    }
  });
}

test('rejects missing, four-part, timestamped and malformed versions before registering tasks', () => {
  for (const version of [undefined, '', '1.0.25.1', '1.0.25.1-SNAPSHOT', '1.0.26-SNAPSHOT.123', '01.0.26', '1.0.26\n']) {
    assert.throws(() => releaseVersion.releaseVersionPlugin(version), /Invalid Harmony release version/);
  }
});
