export { Facet } from './src/main/ets/Facet';
export { FacetConfiguration, FacetPorts } from './src/main/ets/Configuration';
export { FacetBuiltinPlugin } from './src/main/ets/plugins/BuiltinPlugin';
export { EventStore, Params, ParamEntry } from './src/main/ets/EventStore';
export { StableDeviceId } from './src/main/ets/StableDeviceId';
export { DeviceModel } from './src/main/ets/DeviceModel';
export { ConnectionToast } from './src/main/ets/ConnectionToast';
// 窗口几何（planning/205）。导出是为了让 demo 的调试页能直接调**这一段真实代码**——
// 调试页自己再实现一份几何算法的话，验证的就不是线上跑的那份了。
export { WindowGeometryHandler } from './src/main/ets/input/WindowGeometryHandler';
export { InputCommandResult, WindowFrameSample } from './src/main/ets/transport/MessageTypes';
export {
  CancellationToken,
  DeviceCapabilityDescriptor,
  DeviceCapabilityDiagnostics,
  DeviceCapabilityListResult,
  DevicePluginCapability,
  DevicePluginContext,
  DevicePluginError,
  DevicePluginFactory,
  DevicePluginRuntime,
} from './src/main/ets/DevicePluginRuntime';

export {
  AssociatedDataCategory,
  AssociatedDataContribution,
  FacetViewDataProvider,
  ViewDataCaptureContext,
  ViewDataCaptureSession,
  ViewDataNode,
} from './src/main/ets/ViewDataProvider';
