/** Errors cross plugin boundaries as explicit codes, never as inferred message text. */
export class FacetError extends Error {
  constructor(readonly code: string, message: string, readonly details: Record<string, unknown> = {}) {
    super(message);
    this.name = 'FacetError';
  }
}
