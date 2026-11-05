/** Preserve observed values; missing fields never become default/false. */
export function arkuiInputEvidence(attrs: Record<string, Object>): Record<string, Object> {
  const result: Record<string, Object> = {}; result['collector'] = 'arkui-node';
  const mode = attrs['hitTestBehavior'];
  if (typeof mode === 'string' && mode.length <= 128) result['hitTestBehavior'] = mode;
  for (const key of ['enabled', 'touchable']) {
    const value = attrs[key];
    if (typeof value === 'boolean') result[key] = value;
    else if (value === 'true' || value === 'false') result[key] = value === 'true';
  }
  const regions = attrs['responseRegion'];
  if (Array.isArray(regions) && regions.length <= 32 && regions.every((r: Object): boolean => typeof r === 'string' && r.length <= 1024)) result['responseRegion'] = regions;
  return result;
}
