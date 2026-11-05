# Facet 端侧模块

Android、iOS、Harmony 和 Flutter 源码已独立迁入；原生符号/包名改为 Facet，主机运行内核不依赖这些包。各平台的 `facet-plugin.json` 是静态插件描述，不由 Cordis 加载。

- **宿主**：保留原生 transport、请求派发、线程/取消、设备插件 registry。
- **采集与能力**：保留原生树、框架桥、截图、输入、渲染/样式、事件、媒体和调试实现；已有 collector / capability registry 是接入边界。
- **业务边界**：Android 业务类反射改成显式 `Facet.appStateProvider` / `registerVirtualCollector`；Harmony 接口使用仓内 `@facet/interface`。私有 Maven、MTL 发布脚本没有迁入。
- **构建**：iOS `swift build --package-path sdk/ios`（移动端目标由 Xcode 构建）；Android 在 `sdk/android` 运行 `./gradlew :facet-sdk:assembleDebug`；Harmony 在 DevEco 构建 `library`；Flutter 在 `sdk/flutter` 运行 `flutter pub get`。
- **绘制探针**：Android JNI 源码保留；改了 namespace，不能复用旧二进制。用 `-PfacetPaintInspector` 从源码构建，需要 NDK/CMake 和带 JVMTI 头的 JDK；未构建时探针能力不可用。

**状态：源码迁移，尚未原生构建或设备验收。** 内置单体 dispatcher 还需继续拆为细粒度原生插件；当前按平台打包不等于该拆分已完成。既有源码测试一同迁入，统一验证时执行。Compose/SwiftUI 专项 collector 以本次源提交实际包含的实现为准，不把其他分支未合入的内容算进来。
