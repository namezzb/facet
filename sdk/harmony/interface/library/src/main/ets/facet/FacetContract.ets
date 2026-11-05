import { Context } from '@kit.AbilityKit'
import { window } from '@kit.ArkUI'

/**
 * Minimal surface shared by Facet consumers and its optional runtime.
 * Keep this contract independent from the concrete SDK package.
 */
export interface FacetRuntime {
  setWindowStage(windowStage: window.WindowStage): void

  isRunning(): boolean

  start(context: Context): Promise<void>

  handleRemoteURL(url: string): Promise<void>
}

/** Supplied by the shell target that is allowed to load the real SDK. */
export interface FacetRuntimeProvider {
  load(): Promise<FacetRuntime | undefined>
}
