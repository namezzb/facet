const { readFileSync, writeFileSync } = require('node:fs');
const { join } = require('node:path');

/** This SDK keeps its package manifest in the strict JSON subset of JSON5. */
function releaseVersionPlugin(version) {
  // Accept the exact stable/snapshot versions produced by this release workflow.
  // Fail before packaging rather than silently using a stale source version.
  if (typeof version !== 'string'
    || !/^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(?:-SNAPSHOT)?$/.test(version)) {
    throw new Error(`Invalid Harmony release version: ${JSON.stringify(version)}; expected x.y.z or x.y.z-SNAPSHOT`);
  }
  return {
    pluginId: 'facet-release-version',
    apply(context) {
      context.registerTask({
        name: 'facet-release-version',
        run(taskContext) {
          const manifestPath = join(taskContext.modulePath, 'oh-package.json5');
          const manifest = JSON.parse(readFileSync(manifestPath, 'utf8'));
          manifest.version = version;
          writeFileSync(manifestPath, `${JSON.stringify(manifest, null, 2)}\n`);
          console.info(`Facet release version = ${version}`);
        },
        postDependencies: ['default@PreBuild'],
      });
    },
  };
}

module.exports = { releaseVersionPlugin };
