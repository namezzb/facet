# Facet 端侧模块

Android、iOS、Harmony 和 Flutter 源码已独立迁入；原生符号/包名改为 Facet，主机运行内核不依赖这些包。各平台的 `facet-plugin.json` 是静态插件描述，不由 Cordis 加载。

- **宿主**：保留原生 transport、请求派发、线程/取消、设备插件 registry。
- **采集与能力**：保留原生树、框架桥、截图、输入、渲染/样式、事件、媒体和调试实现；已有 collector / capability registry 是接入边界。
- **业务边界**：Android 业务类反射改成显式 `Facet.appStateProvider` / `registerVirtualCollector`；Harmony 接口使用仓内 `@facet/interface`。私有 Maven、MTL 发布脚本没有迁入。
- **构建**：iOS `swift build --package-path sdk/ios`（移动端目标由 Xcode 构建）；Android 在 `sdk/android` 运行 `./gradlew :facet-sdk:assembleDebug`；Harmony 在 DevEco 构建 `library`；Flutter 在 `sdk/flutter` 运行 `flutter pub get`。
- **绘制探针**：Android JNI 源码保留；改了 namespace，不能复用旧二进制。用 `-PfacetPaintInspector` 从源码构建，需要 NDK/CMake 和带 JVMTI 头的 JDK；未构建时探针能力不可用。

**状态：三端请求插件已接线，iOS Simulator / Android AAR / Harmony HAR 编译通过；新 SDK 尚未设备验收。** Flutter 仅源码迁入。既有源码测试一同迁入，统一验证时执行。Compose/SwiftUI 专项 collector 不把其他分支未合入的内容算进来。

## iOS 内置插件装配

```swift
try Facet.start(configuration: FacetConfiguration(
    builtInPlugins: [.capture, .input, .inspect, .extensions]
))
```

`identity` 固定保留；capture/input/inspect/events/logs/debug/extensions/media/webview/frameworks 按需选择。`getBuiltinPlugins` 返回真实目录与启用状态，停用方法返回 `E_PLUGIN_DISABLED`。重配 hook 需要重启 App，SDK 会拒绝同一进程内更换 profile；不承诺 swizzle 热卸载。

请求表与领域处理函数已迁到 `Sources/FacetSDK/Plugins/`。媒体异步会话、framework 回调仍由 transport 适配器持有，但受同一插件目录检查。macOS SwiftPM 与 iOS Simulator 编译通过；尚未运行新 SDK 实例测试。

## Android / Harmony 装配

Android 默认由宿主显式启动，避免 ContentProvider 抢先启用全部插件：

```kotlin
Facet.init(context, FacetConfiguration(
    builtInPlugins = setOf(FacetBuiltinPlugin.CAPTURE, FacetBuiltinPlugin.INPUT)
))
```

Harmony 使用同名枚举，在 `Facet.start` 前设置配置：

```typescript
const configuration = new FacetConfiguration();
configuration.builtInPlugins = [FacetBuiltinPlugin.CAPTURE, FacetBuiltinPlugin.INSPECT];
await Facet.start(context, configuration);
```

两端同样固定保留 identity，支持 `getBuiltinPlugins`、`E_PLUGIN_DISABLED` 和 App 重启后重配。本地与反连共用选择；WebView/事件 hook 按需启用。Android 请求表拆为八个插件，原生后端函数仍在 transport 内待继续抽离；Harmony 领域处理器已移到五个插件，异步媒体/输入仍由 transport 持有并统一校验。

Android 使用公开 `Java-WebSocket:1.6.0`，反连及 TLS 行为留待统一验证。Harmony HAR 当前依赖仓内 interface，编译通过不代表可独立发布。Harmony 原有输入 stub 与部分截图/调试占位没有算作完成能力。
