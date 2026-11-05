export class FacetPorts {
  static readonly DEFAULT_START: number = 47310;
  static readonly DEFAULT_END: number = 47319;
}

export class FacetConfiguration {
  portStart: number;
  portEnd: number;
  sdkVersion: number;
  /** Business-side device identifier supplied by the integrating App, for example UTDID. */
  applicationDeviceId: string | null;

  constructor(
    portStart: number = FacetPorts.DEFAULT_START,
    portEnd: number = FacetPorts.DEFAULT_END,
    sdkVersion: number = 1,
    applicationDeviceId: string | null = null,
  ) {
    this.portStart = portStart;
    this.portEnd = portEnd;
    this.sdkVersion = sdkVersion;
    const normalized = applicationDeviceId?.trim() ?? '';
    this.applicationDeviceId = normalized.length > 0 ? normalized : null;
  }
}
