/**
 * 版本目录与升级预检（原 protocol release-catalog 的收窄迁移）。
 *
 * 纯算法：版本比较（semver + beta 序号；带 commit sha 的源码构建不可比）、目录严格解析
 * （draft 不得发布、版本不得重复）、更新选择（渠道匹配、ready only、requirements 过滤）。
 * 目录只是声明：不含可执行指令，`available` 是「目录里有更新的 ready 版本」，不是「本机装得上」。
 */

export type ReleaseChannel = 'stable' | 'beta';
export type ReleaseStatus = 'draft' | 'ready' | 'withdrawn';

export interface ReleaseNotes { summary: string; changes: string[]; breakingChanges: string[]; upgradeNotes: string[] }
export interface ReleaseComponent { kind: 'npm' | 'ios-sdk' | 'android-sdk' | 'harmony-sdk'; name: string; version: string; required: boolean }
export interface ReleaseRecord {
  version: string;
  channel: ReleaseChannel;
  status: ReleaseStatus;
  notifyEnabled: boolean;
  publishedAt: string | null;
  revision: number;
  updatedAt: string;
  notes: ReleaseNotes;
  components: ReleaseComponent[];
  requirements: { nodeMinVersion?: string; platforms?: string[] };
}
export interface ReleaseCatalog { schemaVersion: 1; catalogRevision: number; updatedAt: string; releases: ReleaseRecord[] }

export interface ReleaseUpdateCheck {
  currentVersion: string;
  /** 不可比较时 available/recommended 必为 null——那是「没法判断」，不是「没有新版」。 */
  currentVersionComparable: boolean;
  channel: ReleaseChannel;
  catalogRevision: number | null;
  checkedAt: string | null;
  lastSuccessAt: string | null;
  fresh: boolean;
  error: string | null;
  releases: ReleaseRecord[];
  available: ReleaseRecord | null;
  recommended: ReleaseRecord | null;
  updateAvailable: boolean;
}

const VERSION = /^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(?:-beta\.(0|[1-9]\d*))?$/;

export function isComparableReleaseVersion(value: string): boolean { return VERSION.test(value); }

/** semver + beta 序号比较；正式版 > beta 版；任一不可比返回 null。 */
export function compareReleaseVersions(a: string, b: string): number | null {
  const x = VERSION.exec(a), y = VERSION.exec(b);
  if (!x || !y) return null;
  for (let i = 1; i <= 3; i++) {
    const delta = Number(x[i]) - Number(y[i]);
    if (delta) return Math.sign(delta);
  }
  if (x[4] === undefined && y[4] !== undefined) return 1;
  if (y[4] === undefined && x[4] !== undefined) return -1;
  return Math.sign(Number(x[4] ?? 0) - Number(y[4] ?? 0));
}

type Obj = Record<string, unknown>;
const object = (value: unknown, label: string): Obj => {
  if (!value || typeof value !== 'object' || Array.isArray(value)) throw new Error(`${label}: expected object`);
  return value as Obj;
};
const string = (value: unknown, label: string, max = 10_000): string => {
  if (typeof value !== 'string' || !value.trim() || value.length > max) throw new Error(`${label}: invalid string`);
  return value;
};
const integer = (value: unknown, label: string): number => {
  if (!Number.isSafeInteger(value) || (value as number) < 1) throw new Error(`${label}: expected positive integer`);
  return value as number;
};
const timestamp = (value: unknown, label: string): string => {
  const s = string(value, label, 40);
  if (!/^\d{4}-\d{2}-\d{2}T.*Z$/.test(s) || !Number.isFinite(Date.parse(s))) throw new Error(`${label}: expected UTC timestamp`);
  return s;
};
const list = (value: unknown, label: string, max = 100): unknown[] => {
  if (!Array.isArray(value) || value.length > max) throw new Error(`${label}: invalid array`);
  return value;
};
const strings = (value: unknown, label: string): string[] => list(value, label).map(x => string(x, label, 4000));
const oneOf = <T extends string>(value: unknown, values: readonly T[], label: string): T => {
  if (!values.includes(value as T)) throw new Error(`${label}: invalid value`);
  return value as T;
};

function parseNotes(value: unknown): ReleaseNotes {
  const n = object(value, 'notes');
  return { summary: string(n['summary'], 'notes.summary', 2000), changes: strings(n['changes'], 'notes.changes'), breakingChanges: strings(n['breakingChanges'], 'notes.breakingChanges'), upgradeNotes: strings(n['upgradeNotes'], 'notes.upgradeNotes') };
}
function parseComponent(value: unknown): ReleaseComponent {
  const c = object(value, 'component');
  return {
    kind: oneOf(c['kind'], ['npm', 'ios-sdk', 'android-sdk', 'harmony-sdk'] as const, 'component.kind'),
    name: string(c['name'], 'component.name', 200),
    version: string(c['version'], 'component.version', 64),
    required: c['required'] === true,
  };
}
function parseReleaseRecord(value: unknown): ReleaseRecord {
  const r = object(value, 'release');
  const requirementsRaw = r['requirements'] === undefined ? {} : object(r['requirements'], 'release.requirements');
  const nodeMinVersion = requirementsRaw['nodeMinVersion'] === undefined ? undefined : string(requirementsRaw['nodeMinVersion'], 'requirements.nodeMinVersion', 40);
  const platforms = requirementsRaw['platforms'] === undefined ? undefined : strings(requirementsRaw['platforms'], 'requirements.platforms');
  return {
    version: string(r['version'], 'release.version', 64),
    channel: oneOf(r['channel'], ['stable', 'beta'] as const, 'release.channel'),
    status: oneOf(r['status'], ['draft', 'ready', 'withdrawn'] as const, 'release.status'),
    notifyEnabled: r['notifyEnabled'] === true,
    publishedAt: r['publishedAt'] === null ? null : string(r['publishedAt'], 'release.publishedAt', 40),
    revision: integer(r['revision'], 'release.revision'),
    updatedAt: timestamp(r['updatedAt'], 'release.updatedAt'),
    notes: parseNotes(r['notes']),
    components: list(r['components'], 'release.components', 200).map(parseComponent),
    requirements: { ...(nodeMinVersion ? { nodeMinVersion } : {}), ...(platforms ? { platforms } : {}) },
  };
}

export function parseReleaseCatalog(value: unknown): ReleaseCatalog {
  const c = object(value, 'catalog');
  if (c['schemaVersion'] !== 1) throw new Error('unsupported release catalog schema');
  const releases = list(c['releases'], 'releases', 500).map(parseReleaseRecord);
  if (releases.some(r => r.status === 'draft')) throw new Error('draft releases must not be published');
  if (new Set(releases.map(r => r.version)).size !== releases.length) throw new Error('duplicate release version');
  return { schemaVersion: 1, catalogRevision: integer(c['catalogRevision'], 'catalogRevision'), updatedAt: timestamp(c['updatedAt'], 'catalog.updatedAt'), releases };
}

/** 选择可用更新：渠道匹配（beta 渠道可见 stable）、ready only、版本更新、requirements 过滤。 */
export function selectReleaseUpdates(releases: readonly ReleaseRecord[], current: string, channel: ReleaseChannel, environment: { nodeVersion?: string; platform?: string } = {}): { available: ReleaseRecord | null; recommended: ReleaseRecord | null } {
  const eligible = releases
    .filter(r => {
      if (r.status !== 'ready' || (r.channel !== channel && !(channel === 'beta' && r.channel === 'stable'))) return false;
      const comparison = compareReleaseVersions(r.version, current);
      if (comparison === null || comparison <= 0) return false;
      if (environment.platform && r.requirements.platforms && !r.requirements.platforms.includes(environment.platform)) return false;
      if (environment.nodeVersion && r.requirements.nodeMinVersion && (compareReleaseVersions(environment.nodeVersion, r.requirements.nodeMinVersion) ?? -1) < 0) return false;
      return true;
    })
    .sort((a, b) => compareReleaseVersions(b.version, a.version) ?? 0);
  return { available: eligible[0] ?? null, recommended: eligible.find(r => r.notifyEnabled) ?? null };
}
