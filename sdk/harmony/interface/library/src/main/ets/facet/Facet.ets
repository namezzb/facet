import { Context } from '@kit.AbilityKit'
import { window } from '@kit.ArkUI'
import { FacetRuntime, FacetRuntimeProvider } from './FacetContract'

/**
 * Lightweight facade used by feature HARs. It stays a no-op until the shell
 * installs a provider for a target that is allowed to include the real SDK.
 */
export class Facet {
  private static provider?: FacetRuntimeProvider
  private static runtime?: FacetRuntime
  private static runtimePromise?: Promise<FacetRuntime | undefined>
  private static startPromise?: Promise<void>
  private static windowStage?: window.WindowStage

  static installRuntimeProvider(provider: FacetRuntimeProvider): void {
    Facet.provider = provider
    Facet.runtime = undefined
    Facet.runtimePromise = undefined
  }

  static setWindowStage(windowStage: window.WindowStage): void {
    Facet.windowStage = windowStage
    Facet.runtime?.setWindowStage(windowStage)
  }

  static isRunning(): boolean {
    return Facet.runtime?.isRunning() ?? false
  }

  static async start(context: Context): Promise<void> {
    if (Facet.isRunning()) {
      return
    }
    if (!Facet.startPromise) {
      Facet.startPromise = Facet.startInternal(context)
    }
    try {
      await Facet.startPromise
    } finally {
      Facet.startPromise = undefined
    }
  }

  static async handleRemoteURL(url: string): Promise<void> {
    const runtime = await Facet.resolveRuntime()
    if (runtime) {
      await runtime.handleRemoteURL(url)
    }
  }

  private static async startInternal(context: Context): Promise<void> {
    const runtime = await Facet.resolveRuntime()
    if (!runtime || runtime.isRunning()) {
      return
    }
    await runtime.start(context)
  }

  private static async resolveRuntime(): Promise<FacetRuntime | undefined> {
    if (Facet.runtime) {
      return Facet.runtime
    }
    if (!Facet.provider) {
      return undefined
    }
    if (!Facet.runtimePromise) {
      Facet.runtimePromise = Facet.provider.load()
    }
    const runtime = await Facet.runtimePromise
    if (runtime) {
      Facet.runtime = runtime
      if (Facet.windowStage) {
        runtime.setWindowStage(Facet.windowStage)
      }
    }
    return runtime
  }
}
