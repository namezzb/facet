# 实现与验收账本

目标：ARCHITECTURE.md 的完整通用能力。当前按用户最新指示快速批量迁移核心代码、编译后提交推送，实例与回归统一后置。

状态：待实现 / 已迁代码待统一验证 / 实例通过 / 平台部分通过。代码迁入、编译通过和设备验收分别记录。

## 当前工作

- 骨架、iOS 只读链路、证据、CLI/MCP/Web、本机使用权已有实例证据。新批次已迁动作/分析、四端 SDK、平台工具、媒体/录制回放、日志/诊断、文件、调试与走查；这些新能力待统一验证。
- 原始参考：coowise2 `cf21b70aca77c2fc8b5d1a461fbe3c9cce4e26e4` 上的新运行骨架；不链接旧 Server/Gateway。
- 2026-11-06 按交接完成通用主机侧长尾接线：actionability 证据、平台 readiness、公开 HTTPS 包源、轮询音视频/触点、逐步快照、录制转测试代码、Playwright fixture、持久日志/marker、iOS 定位与临时安全窗口/console 控制。当前批次只做编译检查，产品、设备与完整回归统一后置。
- 通用迁移以“代码已接线”为阶段终点。原生专用驱动、K1 多作用域与 B01 业务适配不塞进 Core；折叠/复杂窗口/系统弹窗、Hub/relay、私有包源与业务能力经外部插件继续演进并在对应环境验收。

## 完整功能范围

| ID | 能力与验收范围 | 状态 |
|---|---|---|
| K0 | 单作用域运行内核、依赖图、生命周期、清理、旧引用、诊断 | 实例通过 |
| K1 | 多作用域、调用身份/期限/取消、在途任务排空、跨进程边界 | 在途任务排空与 ctx.call 已实现；remote CLI/MCP 已形成跨进程工具边界。多作用域服务可见性和通用服务 RPC 仍是内核后续项 |
| P01 | SDK 连接：连接生命周期、请求关联、超时取消、断线清理、真实 App 信息 | 平台部分通过：iOS |
| P02 | 观测与查询：快照、身份、树/detail/selector/hit-test、几何/来源/未知值 | 平台部分通过；完整渲染语义待 P11 |
| P02a | SDK 观测插件：full/minimal、不可变快照、来源/host/坐标、未知事实、内存上限 | iOS 既有实例通过；Android/Harmony 已接线待验证 |
| P02b | 查询插件：selector、strict、detail、几何候选、离线快照 | 实例通过；渲染状态条件待 P11 |
| P03 | 证据存储：快照/文件引用、历史、导入导出、保留策略、离线读取 | 实例通过 |
| P04 | CLI/MCP：一致工具契约、结构化输出、诊断、取消 | 实例通过：当前已迁能力 |
| P05 | Web 检查器：树/截图/选择/属性/关联数据、运行态管理 | 实例通过：iOS，只读基础检查；完整关联语义待 P12 |
| P06 | 使用权：claim/release、续租/fence、任务所有权、排队/观众 | 实例通过：共享本机目录；执行端 fence 待原生/远程插件 |
| P07 | 动作：语义定位、重验证、输入/按键/焦点、等待、取消、回执与结果未知 | 原生输入、strict 重定位、双帧稳定性、可见/启用/遮挡/可编辑/焦点/清空/派发证据与持久 requestId 回执已接线；设备验收后置 |
| P08 | 发现与能力：USB/网络/配对、多 App 关联、readiness、健康、doctor | 四端清单/doctor/按 serial readiness 已接线；iOS USB readiness 实际探测配对通道，ADB ACK 失败携带现场证据。SDK endpoint 与物理别名归并由连接/设备插件分别证明 |
| P09 | App 生命周期：安装/卸载/启动/停止/列表、包源、校验 | 三端基础命令、iOS 真机 go-ios、制品 SHA 校验与公开 HTTPS 内容寻址包源已接线；真机 App 列表维持明确 unsupported，私有包源外置插件化 |
| P10 | 设备与窗口：唤醒/旋转/重启/折叠/窗口/TV 焦点等平台能力 | Android/Harmony 电源/旋转/重启与 TV 基础按键已接；折叠、复杂窗口和 TV 专用焦点依赖专用驱动，按平台外部插件接入，不进入通用 Core |
| P11 | 视觉与渲染：样式/字体/布局、遮挡/输入/绘制事实、裁剪/取色/测距/diff | 样式/字体/布局原始属性与 paint/render/touch facts 保真输出；边距/diff/取色/裁剪已接。selector/actionability 仅消费 provider 明确给出的 effectiveVisible/occluded，不从缺失值推断 |
| P12 | 关联数据：self/subtree、共享数据、来源、未知扩展数据保留 | 已迁代码待统一验证 |
| P13 | LiveView：编码/降级、有界队列、音频、触点、媒体诊断 | 短时证据与轮询媒体会话均已接线；会话有界保留 JPEG/H.264/Opus 和 userInteraction/触点事件，显式 stop 收口。系统级流由平台媒体插件提供 |
| P14 | 录制回放：操作时间线/快照、视频/抽帧/标注、导入导出、replay | 时间线/回放/MP4/抽帧/标注已接；录制可选最多 20 个逐步后置证据，并生成 Vitest/Playwright/standalone 候选代码；坐标步骤保留 TODO |
| P15 | 日志文件：三端日志、过滤/轮转/离线 marker、文件传输与 scope | 三端限时日志与文件 scope 已接；持久会话支持 4 MiB 默认轮转、64 MiB 总上限、marker、游标回读和 ZIP 导出。远程上传由外部插件消费导出包 |
| P16 | 平台诊断：崩溃、进程、定位、受控 exec、底层工具就绪 | iOS 真机进程/崩溃/受控报告、受控 exec、工具就绪与 go-ios 定位模拟/重置已接；其他平台专用诊断按 capability 插件扩展 |
| P17 | 调试控制：watcher、系统弹窗、popup shield、设计模式与保护状态租约 | App watcher/popup shield/设计模式及带主机 TTL 的 touch visualizer、window secure bypass、console capture 已接；系统进程弹窗属于设备插件，不由 App SDK 冒充 |
| P18 | 走查：标注/评论/状态、证据导出、复验关联 | 离线服务/CLI/MCP、形状绑定/测距、评论/状态/复验证据、SVG/完整包导入导出、走查 Web 界面（offline-review）、录制时间锚、截图烧录/裁剪（sharp，像素级实例通过）已接线 |
| P19 | 设计 Token：catalog、匹配/归属、写死值证据、多模式版本、覆盖率 | 算法/工具/文件 catalog provider 与 CLI/MCP `--design-catalog` 装配已接线；消费界面待接（P20） |
| P20 | 组织界面：多标签/快照、世界画布/泳道、设备墙、移动端布局 | 持久世界画布/泳道/设备槽/证据编排契约与 CLI/MCP 已接；工作台提供 Canvas/Workspace/Agents/Devices/Plugins 多标签、设备墙聚合与移动端布局；复杂画布编辑待产品验收 |
| P21 | Agent：AgentChat、ACP/多 Agent、文件与 diff、会话和选择上下文 | 工作区文件/Git diff、外部 agents.json、ACP 多会话/转录/权限档位与 CLI/MCP 已接；工作台提供会话启动、对话、转录、取消与关闭；提问/逐项审批 UI、会话恢复与真实 Agent 验收后置 |
| P22 | 自动化：locator/断言、Vitest/Playwright fixtures、租约、trace 与报告 | Locator/轮询断言/trace/harness 已迁；Playwright 结构化 fixture、失败层级证据 ZIP、trace 附件和录制转测试代码已接线；live 设备验收后置 |
| P23 | 插件分发：安装/更新/审批/回滚、懒激活、Panel/overlay、secret/fetch/存储 | 登记/审批/回滚/受信装载已接；manifest 权限驱动的私有 KV、Keychain/挂载 secret、HTTPS fetch、Panel/overlay 声明与工具目录已接线；按需 load 仍由显式工具触发，低信任进程隔离不在当前同进程宿主范围 |
| P24 | 远程：device-host/client、Hub/relay、共享、认证与所有权 | `device-host` profile、非 loopback API token、remote CLI/MCP 已接线；写操作仍复用任务/lease 工具。Hub/relay 不作为 Core，团队共享与反向连接由外部插件实现 |
| P25 | 运维：依赖准备、版本目录、升级预检/维护/恢复、主机升级、guides | 版本目录/升级预检、依赖就绪、内置 guides、64 MiB 有界备份与隔离恢复暂存已接；运行中不覆盖数据，主机二进制升级由外部分发器消费预检结果 |
| N01 | Android SDK：原生采集/输入/截图/生命周期、业务中立扩展点 | 请求插件已接线、AAR 编译通过；后端抽离/设备验收待完成 |
| N02 | iOS SDK：原生采集/输入/截图/生命周期、业务中立扩展点 | 领域请求插件已接线、Simulator 编译通过；资源抽离/设备验收待完成 |
| N03 | Harmony SDK：ArkUI/窗口/输入/截图、业务中立扩展点 | 领域请求插件已接线、HAR 编译通过；异步后端抽离/设备验收待完成 |
| N04 | 框架采集：WebView/Flutter/Compose/SwiftUI/自绘，分别记录平台覆盖 | 已迁源码；原生拆分/构建/设备验收待完成 |
| B01 | 外部业务适配：OneArch/网络/Mock/埋点/路由/任务平台，真实业务独立 E2E | 通用仓只交付插件接入、权限与宿主资源；具体实现刻意留在业务插件仓，需真实业务独立 E2E |

## 验收记录

每条记录注明插件、测试命令、实例/平台、结果、剩余限制。提交历史给出代码版本，不保存运行数据和敏感信息。

### K0 · 独立运行骨架

- `pnpm typecheck && pnpm test && pnpm build && pnpm smoke`：13 项测试通过；真实子进程 HTTP 验证服务调用、依赖停用/清理、重新激活代次与正常退出。
- 使用独立依赖与 lockfile；运行时不导入旧仓库。当前只证明运行机制，不证明设备能力。

### P01 · SDK WebSocket 直连

- `pnpm exec vitest run test/sdk-ws.test.ts`：7 项通过，覆盖真实 WebSocket 帧、乱序响应、取消/超时、在途上限、只读方法限制、断线、协议错误、资源回滚与新会话。
- `node scripts/smoke-sdk.mjs --url ws://127.0.0.1:47300 --app com.coowise.demo.coowise`：专用 Facet-Dev 模拟器（iOS 26.5）、源码构建 Demo、SDK 1.0.2、402×874；身份读取、清理、旧引用拒绝、新会话均 PASS。
- 完全直连 SDK，不运行旧 Server/Gateway。连接恢复显式重启插件，未发任何设备写请求。Android/Harmony 真端验证留待对应平台插件；原生 SDK 尚未迁入本仓。

### P02a · iOS 原生观测

- `pnpm exec vitest run test/observe-ios.test.ts`：6 项，验证来源/host 关联、screen-logical 坐标、unknown、扩展字段、schema/预算拒绝、快照副本隔离、容量与字节上限、取消和依赖恢复。
- `node scripts/smoke-observe.mjs --url ws://127.0.0.1:47300 --app com.coowise.demo.coowise`：真实 Demo full/minimal 各 154 个节点；唯一引用、缓存不可变、依赖恢复换会话均 PASS。
- 每次捕获重新读取设备信息，共享一次 deadline；不把连接时缓存的屏幕尺寸视为当前尺寸。原始节点属性和 envelope 扩展完整保留，其他平台 schema 明确拒绝。
- P02 整体仍未完成：完整渲染语义与其余平台分别后续验收。截图通过独立媒体/证据能力接入，当前快照是结构观测。

### P02b · 离线节点查询

- `pnpm exec vitest run test/query.test.ts`：5 项，覆盖 and/or、descendant、has/hasNot、文本与状态过滤、id→label 级联、线性正则、nth/pick、AST/图结构验证、strict 先于分页、跨快照引用拒绝。
- `node scripts/smoke-query.mjs --url ws://127.0.0.1:47300 --app com.coowise.demo.coowise`：捕获 154 个真实节点后停用 SDK，查询插件继续完成文字匹配、strict、详情和几何候选读取，PASS。
- 字符串模式为精确匹配；包含/忽略大小写用 TextPattern。树序按真实父子关系生成，不解析 stablePath。几何候选不等于命中测试，visible/occluded 明确报不可观测；完整绘制/输入语义留待 P11。

### P03 · 证据存储

- 迁移旧仓 `recording/dir-lock.ts`、`plugins/installer/lock.ts`、`shared/zip-async.ts`，保留目录串行、跨进程租约与异步压缩；原子 staging→rename，树和附件独立文件，SHA-256 校验，自包含 ZIP。
- `pnpm typecheck && pnpm build`；只跑存储的 2 项高风险测试（路径/解压预算/篡改）和受共享校验函数移动影响的 5 项查询测试，均通过。
- `node scripts/smoke-evidence.mjs --url ws://127.0.0.1:47300 --app com.coowise.demo.coowise`：真实 iOS 154 节点、479367 字节 PNG；停止全部插件后仅启动存储/查询，磁盘回读、离线查询、ZIP 往返、截图哈希、pin/保留策略均 PASS。
- 标题默认 pin；按字节/数量/年龄显式 prune，保留 pinned 与最新证据，超额如实报告。截图有独立采集时刻，不宣称与树原子同步。新格式不做旧包兼容；走查/分享的自动 pin 在各自插件接入时实现。
- 按用户最新要求：迁移优先，每插件 typecheck/build + 一次真实实例验证；只新增高风险边界测试，全量测试放到阶段收尾。

### P04 · CLI / MCP 入口

- 同一工具目录向 CLI 与 MCP 暴露当前 12 项离线工具、2 项在线工具；严格 JSON Schema、统一 callId/result/error；注册跟随所属插件的 AbortSignal 清理，不在卸载阶段调用已失效的服务引用。
- `pnpm typecheck && pnpm build`；新增 1 项高风险边界测试，覆盖参数错误、调用取消、提供者停用后的在途取消/工具撤销和重新激活。
- `node scripts/smoke-entrypoints.mjs --url ws://127.0.0.1:47300 --app com.coowise.demo.coowise`：CLI 真采集 154 节点与 PNG、正常退出；独立 CLI 离线查询；官方 MCP Client 启动真实 stdio 子进程、初始化、目录一致、同证据查询、错误输出与进程退出均 PASS。
- `node dist/cli.js` 或 `pnpm facet`；无 SDK URL 时只加载离线插件，无 HTTP/Gateway。MCP 使用固定 1.29.0 SDK，HTTP/远程入口留待 P24。取消传递到 SDK；已开始的原子存储事务等待真实结果，不把已提交写入误报取消。完整内核调用边界仍属 K1。

### P05 · 真实设备 Web 检查器

- 复用已有 loopback HTTP、来源校验、插件管理与启动脚本，接入同一工具目录；新增 `device-inspector` 装配。入口为证据历史、树/文字搜索、截图与几何候选、节点属性/原始扩展数据/共享元数据；运行态位于 `/runtime`。
- `pnpm typecheck && pnpm build`、3 项原有 HTTP 测试通过；有头 IAB 实例验收：读取 CLI 证据（154 节点）、页面真采集新证据（151 节点、1206×2622 PNG）、搜索输入节点、属性/坐标叠加、截图候选、停用 SDK 后离线查看、恢复 SDK 后依赖代次 2，均通过；浏览器无 error/warn，验证标签已关闭。
- 截图按真实比例缩放；比例不符时禁止叠加。截图点击展示几何候选，完整遮挡/输入命中属于 P11；原始关联数据保留并可展开，语义解析属于 P12。窄窗口布局已实际查看；多设备工作台留待 P20。
- 启动脚本保存并复用 profile、SDK URL 与数据目录；`--restart` 不会回到示例装配。服务已启动于 `http://127.0.0.1:49191`，独立数据目录 `.run/cli-evidence`。
- 只读链路阶段收尾：一次全量 34 项测试与真实子进程运行态 smoke 通过。未逐插件反复运行全量测试。

### P06 · 本机使用权

- 迁移旧仓 LeaseStore / LeaseAllocator 的租约与 FIFO 算法，接入已迁入的跨进程目录锁；机器级 ledger 原子持久化，任务 token 只存 SHA-256，默认 `~/.facet/control`，独立于工作区证据目录。相同 SDK 自报身份共享 authorityTarget；这些 ID 不保证跨 App 相同，物理身份归并仍待完成。
- 提供任务创建/续期/关闭、claim/续租/release、排队领取/取消、观众 TTL 和不含凭据的状态。相同标签不是相同身份；renew/release 必须携带准确 fence 与任务 token。卸载只排空本插件事务，任务由显式 close 或 TTL 结束，支持短生命周期 CLI。
- `pnpm typecheck && pnpm build`；2 项高风险测试通过（身份/持久 fence/任务清理；取消过期旧 ticket 不能释放同 owner 的新 fence）。
- `node scripts/smoke-authority.mjs --url ws://127.0.0.1:47300 --app com.coowise.demo.coowise`：12 个独立 CLI 子进程共享 ledger，真实 SDK 读取通过 guard 派发，跨进程冲突/续租/FIFO/观众/旧 fence 拒绝/TTL/任务关闭均 PASS。
- 保证范围为同一机器、同一 authority directory 的调用方；SDK 尚无远端 fence 校验，其他主机或绕过 Facet 的客户端不受此锁约束。`--control` 在设备离线时仍能管理任务；离线证据 profile 不需要装此插件。受控写入接线属于 P07。

### P07a · 受控 SDK 输入（待统一验证）

- 迁移 iOS `inputCommand` 语义，接入 Facet authority；每次写入前重读设备身份、校验真实 lease 到期时间、session 和 native runtimeId。
- 支持 tap/doubleTap/longPress/swipe/text/key/dismissKeyboard；WebSocket 写入发送后遇到取消、超时、断线统一报告 unknown，不自动重放；明确区分 SDK acknowledged 与任务验证成功。
- CLI/MCP 共用 `facet_input`。本批仅 `pnpm typecheck && pnpm build` 通过；未执行新设备写入、未跑回归。框架虚拟节点输入和远端 fence 仍未覆盖。

### P07b · 语义动作与等待（待统一验证）

- 迁移 swipe-geometry 与 text-entry 流程：新鲜快照 strict 定位、两帧稳定性、原生身份守卫；fill/clear 聚焦、最多 500 次退格、确认空值后填入并复验。无法观测的值不当成空字符串。
- actions 插件独立提供 perform/wait，CLI/MCP 暴露 `facet_action` / `facet_wait`；请求 ID 原子占位并保存结果，进程中断保留 unknown，重复请求不重新派发。SDK 回执与字段值复验分开。
- `pnpm typecheck && pnpm build` 通过；本批未执行设备动作与回归。完整遮挡事实、跨框架输入、动作证据归档与统一验收仍待推进。

### P11 / P12 / P19 · 离线分析（待统一验证）

- 直接迁入旧 protocol 的 layout-spacing、paint-evidence、render-evidence、design-tokens 算法；收窄输入模型，移除旧 Server/Gateway/protocol 包依赖。
- inspection 插件提供几何边距、最近祖先 per-category self/subtree 继承与共享引用解引用、视觉原始事实、快照 diff。design-tokens 插件接受外部 catalog，保留颜色距离、模式取值、绑定/候选及覆盖率算法；不含业务 catalog。
- CLI/MCP 增加 facet_spacing / facet_associated / facet_visual / facet_diff / facet_design_tokens。未知几何不补零；几何候选不冒充真实遮挡结论。
- `pnpm typecheck && pnpm build` 通过。原生绘制/窗口映射、完整视觉裁剪与 Token 平台投影仍需统一实例验收；未跑新测试。

### N01–N04 · 四端源码独立迁入（未原生构建）

- 从参考仓 **tracked HEAD** 迁入 387 份 SDK 源码/构建配置/既有测试，未读取其未提交修改；另迁 watcher golden fixture，原生包、符号和 DOM bridge 统一 Facet 命名。清单见 sdk/MIGRATION.json。
- 保留 Android/iOS/Harmony 原生采集、截图/输入、渲染事实、WebView/Flutter 桥、DevicePluginRuntime/CollectorRegistry、媒体/事件/调试代码。按平台提供 native-static-plugin 描述，内核不加载原生代码。
- 移除私有 Maven、MTL/tcpkg 发布依赖；Harmony 接口切换仓内依赖。Android 业务 recorder 反射改 appStateProvider；虚拟树改显式 registerVirtualCollector 或配置工厂。
- Android JNI 只迁源码；namespace 已更改，旧 .so 不复用，可用 -PfacetPaintInspector 重建。没有声明绘制探针已经可用。
- **验证等级：源码迁入 + 静态路径/依赖检查。未执行原生构建、原生测试或装机。** 原生单体 dispatcher 尚需继续拆为细粒度插件，其他分支的 Compose/SwiftUI 专项 collector 没有冒充已迁。

### P08 / P15 / 原生扩展入口（待统一验证）

- 新增 `facet_sdk_read` / `facet_capabilities` / `facet_capability_invoke`，读取 SDK 事件、console、窗口与调试状态；动态查询原生 registry 的版本/方法/readiness，调用前再次检查实际声明。
- 原生扩展调用独立契约，统一经过任务/租约/会话/设备身份校验；不解释业务 payload、不执行 rawCommand、不做写入重试。requestId 用于原生关联，当前不承诺此入口持久去重或远端执行 fence。
- `pnpm typecheck && pnpm build` 通过；未执行新扩展调用。原生日志启停、事件订阅、跨平台设备发现、文件与系统工具仍待接线。

### N02 · iOS 内置插件分发

- 将 RequestHandler 的领域处理器迁入 identity/capture/input/inspect/events/logs/debug/extensions 八个插件文件；原分发入口只保留路由与编码。media/webview/frameworks 纳入同一目录与启动选择。
- FacetConfiguration 选择 builtInPlugins，identity 固定保留；本地与反连 transport 均在特殊分支前检查插件状态，关闭的能力返回 E_PLUGIN_DISABLED。getBuiltinPlugins 可经 facet_sdk_read 查看真实方法归属。
- 采集/媒体 patcher、WebView/虚拟树安装、调试与事件 hook 按选定插件启用；改变已安装 hook 的 profile 必须重启 App，拒绝假热卸载。
- SwiftPM macOS 编译与 Xcode iOS Simulator 双架构编译通过。没有装机或运行实例测试；media 回调与原生资源进一步抽离仍待迁移，Android/Harmony 对应分发尚未拆分。

### P02 / P07 · 三端观测与 Android 输入接线

- observe-ios 迁为 observe-sdk，同一 displayItems 契约分别处理 UIKit pt、Android physical px→dp、ArkUI vp；native runtimeId/source/host 保留平台区别，原始属性不被坐标归一化覆盖。
- 证据读写接受 pt/dp/vp，Android paint/render 事实按原生缩放规则解析。已有 smoke/测试入口跟随重命名，未执行测试。
- 输入守卫扩展至 Android 原生 runtimeId，语义动作沿用同一契约；Harmony SDK 手势是显式 stub，继续拒绝，等待设备面 provider，未伪造输入可用。
- `pnpm typecheck && pnpm build` 通过。Android/Harmony 真端采集与 Android 输入、复杂窗口/框架坐标统一留待实例验证。

### N01 / N03 · Android / Harmony 原生请求插件

- Android 将同步请求表拆成八个插件，Harmony 将领域处理器移入 identity/capture/inspect/events/debug 五个插件；异步 capture/input/media/extensions 入口共用同一启用检查。getBuiltinPlugins 返回归属与状态，停用方法明确 E_PLUGIN_DISABLED。
- 两端配置支持 builtInPlugins，identity 固定保留；本地与反连保持同一选择，冷配置复制保存，同进程更换需重启 App。WebView、事件和调试 hook 按需接入。Android 默认改为宿主显式 Facet.init，避免自动 ContentProvider 抢先固定全量 profile。
- Android 私有 WebSocket 坐标改为公开 Java-WebSocket 1.6.0 / RFC6455；Harmony 使用仓内 interface。既有测试仅同步路径和初始化配置，本批没有执行测试。
- 验证：pnpm typecheck + build、JDK 11 / Gradle 6.8.3 assembleDebug、DevEco hvigorw assembleHar 均通过。Android JNI 未启用；Harmony HAR 有仓内依赖打包提示；未装机、未跑设备动作、反连/TLS 或回归。
- 后续：Android 后端函数仍在 WebSocketServer，三端媒体与异步资源继续抽离；Harmony 原有输入 stub、部分截图/调试占位不计为已实现。统一设备与回归验证后置。

### P08 · 按需平台清单 / doctor

- 从参考提交直接迁入 ADB/HDC 二进制发现和设备列表解析、SimctlInventorySource 及其运行时缺失/JSON/超时诊断；移除旧 logger、protocol 和 Gateway 依赖。三平台各自提供服务和 CLI/MCP 工具，使用 --platform-tools 显式加载，无定时轮询。
- 子进程通过有界执行器管理：每插件最多 8 个、输出 4 MiB、deadline/取消/卸载 SIGKILL 并等待退出；不启动设备、安装 App、建立转发或重启共享 daemon。ADB/HDC 查询命令本身可能启动其本机 daemon。
- 清单身份保留平台 serial，与 SDK 身份/authorityTarget 区分；HDC 仅清单可见时授权保持 unknown。doctor 只证明工具可执行，不代表设备或 SDK 已就绪。
- pnpm typecheck + build 通过；按当前节奏未执行平台工具实例或新测试。SDK 扫描、配对、多 App 选路、iOS 真机发现及修复运维仍待接入。

### P09 / P10 · App 生命周期与基础设备控制

- 复用旧 device-management 的命令构造和包版本、前台、锁屏、电源解析算法，移入独立设备管理插件；共享平台工具代码移到 adapters，插件间只依赖 discovery / authority 契约。
- Android/Harmony/Simulator 接入 apps、install、uninstall、launch、stop；Android/Harmony 接入 wake/sleep/rotate。保留 testOnly 安装、Harmony ability、Simulator argv / plist 转换、系统 App 范围、未知状态。Simulator 不支持的电源/旋转明确拒绝。
- --platform-tools 提供只读 App 列表与目标键；另加 --control 才装配写入工具。写入前重新看设备可见性，Harmony 补 shell 探针；检查任务/准确 lease/目标及逐命令到期时间。无自动重放，部分步骤或发送后失败返回 unknown；清理/ledger 错误不覆盖已知回执。
- 制品先复制到本次拥有的私有临时目录，APK/HAP 支持 SHA-256 校验，再交平台工具；退出清理。当前只接本地文件与解包 .app，远程包源/ZIP/IPA/iOS 真机/重启折叠等仍待迁移。
- 身份限制已修正文档：SDK 自报 ID 并非普遍物理身份；本批平台 serial 租约尚不与 SDK 或 USB/网络别名自动归并。可信身份绑定继续留在核心边界待办。
- 验证：pnpm typecheck + build、diff 检查、隔离 CLI 工具目录装配（9 个新 App/管理工具）通过；没有执行设备命令、装包或回归。

### P13 / P15 · 媒体帧与 SDK 事件

- 从参考提交迁入 H.264 / Opus 帧协议和 SPS 尺寸解析；SDK adapter 增加有界订阅、取消清理和受控 start/stop/keyframe。媒体插件按时长/帧数/字节预算保留流前缀，超限如实计数。
- facet_media_capture 先采真实 minimal 树，再采 app-render 流；原始帧和 media.json 归档到同一证据。记录实际 codec/backend、停止回执、时钟与截断，不声称可播放视频、无损录制或树帧原子同步。
- 媒体启动前校验当前身份/会话和租约；清理在仲裁内尝试，取消/超时后不自动重启。SDK 卸载等待采集排空再关闭 socket。原生没有跨主机 fence；Android/Harmony 流仍有全局所有权限制，不能阻止绕过 Facet 的客户端干扰。
- facet_events 提供当前连接的序号/过滤/游标与缺口计数，512 条/2 MiB、单条 256 KiB；不缓存媒体帧，不主动开启 console，不持久化日志。
- pnpm typecheck + build、diff 检查、模拟 SDK 目录装配（38 个工具，新增 2 个；仅 getDeviceInfo）通过。没有执行媒体采集、设备操作或回归。持续预览、音频开关、触点、录制封装与平台日志待迁。

### P14 · 交互录制 / 离线分析 / 受控回放

- 复用旧 recording-timeline、replay-export 算法与 ReplayEngine 的顺序执行结构；移除 loopback HTTP 和旧 Server 依赖。拆为 recording-capture / recording-analysis / replay 三个插件，通过证据、观测、查询、动作与 authority 契约协作。
- 被动订阅 userInteraction，保存真实起始树、原始交互、SDK 时间与主机收件时间、缺口统计；有界 60 秒/2000 步/2 MiB。没有启用触摸 hook，未上报的交互不可见。证据 ZIP 已有导入导出能力；不是完整视频录制。
- 离线时间线复用相邻步骤与时间换算。候选脚本保留旧转换算法的 selector 优先、推断等待/断言，明确 reviewRequired；文本语义和坐标不能直接转成执行授权。
- facet.replay.v1 执行 action/wait/assert/snapshot，前置校验全部 selector，最多 100 步；动作复用现有新鲜定位、使用权、会话和请求回执。失败/unknown 立即停止；完成、acknowledged、verified 分开呈现。原子占位保存整次回放结果，中断保留 unknown；同请求不再次执行。assert 通过真实查询计数，不把未知状态当 true/false。
- pnpm typecheck + build 通过；一次隔离模拟 SDK 接线检查通过：42 个工具、事件→证据→离线时间线/候选、断言失败阻止后续输入、重复 requestId 不发 SDK 请求。没有真实设备操作或全量回归。视频封装/逐步快照合包/抽帧标注、坐标与文本候选转换仍待迁移验证。

### P08 / P15 / P16 · 系统日志与 iOS 真机诊断

- 从参考提交迁入 Android epoch logcat、Harmony HiLog、iOS ostrace 的级别/时间/UID/PID/可执行名解析与命令组装；三端分别提供 logs 插件。按明确 App/设备采集，过滤、续行合并、原始级别、时间来源、截断与退出信息保留。
- 日志限时 60 秒、2000 条、4 MiB 结果/8 MiB 原始输入、64 KiB 单行；进程由本插件持有，停止先 SIGTERM、500 ms 后 SIGKILL，并等待 close。返回 readerConfirmed，不把进程启动当读端就绪。无重启监督、持久轮转、marker、离线日志存储；HiLog 年份/时区显式记为主机推断。
- 新增 ios-usb 清单/doctor，设备可见不等于配对/通道已验证。go-ios 取 PATH 或 FACET_GO_IOS_BIN，不使用旧 Gateway、不自动配对/建 tunnel；本机 go-ios 1.2.0 help 已核对 ps/crash/ostrace 参数。
- iOS 诊断插件接入进程/崩溃列表，未知 JSON 保留 raw，不伪装为空；报告读取要求 task/平台 serial lease，暂存后校验单文件、8 MiB 响应与 SHA-256，结束清理。8 MiB 是响应校验，拷贝阶段未实现磁盘硬配额。其他平台崩溃/进程、Simulator 系统日志与真机 App 管理待迁。
- pnpm typecheck + build、diff 检查通过。一次隔离 go-ios fixture 接线检查验证日志续行、SIGKILL 升级/子进程退出、进程列表、错误租约拒绝、报告内容/哈希/临时目录清理；Android/Harmony 仅解析样例，iOS target 工具另做无设备 CLI 检查。没有真实设备操作或全量回归。

### P15 · 文件 scope 与受控传输

- 直接迁入参考提交的 device-files 命令构造、scope/相对路径校验、run-as 与 devicectl 分支，改用 Facet 目标/执行器；无旧 Server/Gateway 包依赖。三个平台独立 files 插件，契约提供 scopes/list/transfer，CLI/MCP 共用。
- 保留原始范围：Android app-data/app-private/external（private 要 debuggable），Harmony 仅 external=/data/local/tmp，iOS 真机 App 容器 push/pull；iOS list/remove 与 Simulator 文件明确未实现。scope 为逻辑路径/OS 权限约束，尚无对恶意 symlink 的隔离。
- push 使用本地文件或内联字节，固定到自有暂存后 SHA-256 校验；pull 只接受单个普通文件，读取前 stat、读取中累计限制 32 MiB。传输阶段尚无磁盘硬配额，远端大小/哈希也未复验，不把命令 acknowledged 当作 App 已加载内容。
- transfer 要求准确 task/lease/平台目标；预留五秒收尾时间，写入失败不重试。Android 暂存改 UUID，首次写入失败/取消也进入清理；清理只接受本次生成的暂存路径，有独立短期限，清理失败进入 warnings。删除/推送拒绝 scope 根，路径 traversal/命令字符明确拒绝。
- pnpm typecheck + build、diff 检查通过。一轮隔离 ADB fixture 验证私有 push/pull/list、本地源哈希、根/越界拒绝、写入暂存后取消、子进程退出及两侧暂存清理；含平台与 control 的目录现有 63 个工具。本批未操作真实设备，其他平台命令与全量回归留待统一验证。
- P17 前置核对：设计模式已有原生 holder/TTL；watcher/popup/console 等尚无统一原生到期撤销，Harmony 部分状态仍是占位。后续迁调试控制必须同时处理这些状态边界，不能把主机请求锁说成设备状态租约。


### P17 · 临时调试控制（待统一设备验证）

- 新增 `facet_debug_status` / `facet_debug_control`：复用双端 App watcher 与设计模式，iOS popup shield 接入实际权限/剪贴板 hook。主机仍经 task/lease、当前连接、SDK 身份与实际方法目录校验；Android popup shield 只有配置存储，Harmony 仍有占位，本入口明确不支持。
- Android/iOS 原生 debug 插件新增临时 watcher 覆盖，iOS 另支持 popupShield；每项独占 holder、最多 60 秒、不写持久配置。读取配置/执行点击/权限拦截时检查到期，App 暂停时不依赖主机定时器；原有基线配置保留，到期或显式释放时重新生效。iOS 原有持久化 setter 同时更新运行 hook，避免存储值与实际拦截状态分离。
- CLI 短连接可留下有界临时覆盖；相同 task/fence 可另起连接释放，不自动续租。设计模式复用原生多 holder 租约，仍要求至少一个活控制连接。holder 派生自任务凭据与 fence，不回传原始凭据；这不是原生认证或跨主机 fence。task close 不会立即远程撤销；RPC 可能迟到，原生 TTL 不承诺与主机 wall-clock 到期原子一致。
- watcher 开启后，既有采集/查询闸门可能自动点击 App 元素；显式处理要求当前持有 watcher 租约，过去的点击不随释放撤销。系统权限弹窗的设备面 watcher、window-secure/console 临时控制、触点控制尚未接入本入口。
- 最小验证：`pnpm typecheck && pnpm build`、`pnpm exec vitest run test/debug.test.ts`（1 项：使用权/平台能力/工具 schema/holder 隐私/断线 unknown 不重试）通过；Android `:facet-sdk:assembleDebug`、iOS Simulator arm64/x86_64 build 通过。
- Swift 原生到期/互斥/基线保留用例 1 项通过：在临时 SwiftPM 包中链接同一 Sources，只加入 DebugLeasesTests。原目录 `swift test --filter DebugLeasesTests` 会编译全部测试，因既有 VirtualViewTreeCollectorTests 在 macOS 引用了 UIKit-only 类型而失败；未将它计为通过，完整原生测试适配留到统一回归。无装机、无新设备动作、无全量回归；hook 的真实系统权限效果仍待统一设备验收。


### P18 · 走查与证据交付（待统一产品验证）

- 直接迁入原 protocol 的 shape geometry、target-nodes、ref-ancestry、状态图与 snapshot/review-screenshot SVG 算法；适配 Facet 不可变证据与原生树，不依赖旧 Server/Web/Hub。六种形状、subject/reference 多节点、area、逻辑坐标、节点边测距与命名空间扩展保留；几何建议不冒充遮挡/真实输入命中。
- 独立 reviews 插件保存文本、评论、结论历史、复验记录、execution/stale；创建 requestId 去重，更新/删除要求 revision，目录锁内重读后原子替换，避免短命 CLI 覆盖对方修改。损坏库明确失败，不清空重建；每库 5000 条/8 MiB，每条 256 KiB。证据在创建/关联时固定，显式删除仍允许，list 会显示 evidenceMissing；删除走查不自动解除证据固定。
- 新增 8 个 `facet_review_*` 工具。CLI/MCP actor 固定 agent，只能置 open/fixed-pending-review；受信入口可调用 user 路径，verified 必须关联 passed 复验声明与实际存在的同 App/平台证据。这里校验的是关联与声明，未运行测试或替代人工结论；带身份认证的人工 UI 仍待接入，Node 插件间 actor/namespace 不是 OS 权限隔离。
- 专用 review ZIP 携带记录、原始/复验证据包、逻辑坐标 SVG 覆盖层；最多 100 条/8 份证据/64 MiB（包含内层展开预算）。导入重分配本地主键/证据 ID，按 origin store/id 去重，保留本地修改；导入结论标记 imported，不当成本机复核。证据与走查分开落盘，失败可能留下已导入的固定证据，错误给出 ID；最终提交/清理失败时应先回读再清理。普通 evidence_export 不自动附加走查，使用 review_export。
- `pnpm typecheck && pnpm build`、`pnpm exec vitest run test/reviews.test.ts`：2 项通过，覆盖完整离线往返、两个运行实例竞争、状态边界、几何测距、SVG 文本转义、缺失证据、导入篡改与损坏库不覆盖。未跑设备/全量回归；Web 编辑器、人工入口、截图烧录/裁剪、录制视频时间锚和 Hub 同步仍待后续插件。

### P19 · 外部 catalog 插件装配（待统一产品验证）

- 新增 `tokenCatalog` 契约：版本列表、按端读取、可选的 context（模式轴）与 annotate（源码引用/调用点事实）收窄入口；算法与装配不写死业务 catalog，业务插件可另起 provider 提供同一契约。`facet_design_tokens`（inline catalog）保持不变，两者可并存。
- 文件 provider 插件：目录内 `catalog.json` 为默认那份、`*.catalog.json` 文件名为 label；按 mtime 重读变更文件，不常驻 watcher；结构不合法如实报 problems，不静默跳过默认那份。请求版本认 `version` 或 label，platform 不匹配的 catalog 不提供。
- 新工具 `facet_design_tokens_catalog`（CLI/MCP 同目录）：默认/版本/label 选 catalog，axis 请求 › provider context › 无（对全部模式比），响应如实带 `status: ok/noCatalog/invalidCatalog/unknownVersion`、`catalogVersions`、`modeSource`、覆盖率与按根 results；支持 `pairWith` 跨模式配对（要求两快照根数一致）、`status` 过滤与 `summary`。从原 service 迁入 `readReferences`/`readFacts` 形状校验，evaluate 契约扩展 references/facts 收窄输入。
- 装配：`agentProfile` / `device-inspector` / CLI `--design-catalog DIR` 与 `main --design-catalog`；未指定时不装 provider 与工具，离线基础工具不受影响。
- 验证：`pnpm typecheck && pnpm build`；`pnpm test` 全量 42 项通过（新增 `test/token-catalog.test.ts` 3 项：默认/label/平台过滤/axis 来源/过滤/summary/mtime 重读、unknownVersion/invalidCatalog/noCatalog 状态、pairWith 根数拒绝与未装配时工具不注册）；CLI 冒烟：`facet tools --design-catalog DIR` 列出该工具、不带参数不出现。未跑设备；消费界面与 annotate/context 的业务 provider 留待 P20 及后续。

### P20 · 走查 Web 界面（起步，实例通过）

- 新增 `offline-review` 装配：离线证据/查询/走查插件加走查页面，Inspector 以 `page: 'review'` 提供页面与 API；无设备连接、无 Gateway 与使用权依赖，与 ARCHITECTURE 的 profile 目标一致。
- 走查页面（web/review.*）：证据历史回读；截图 + 服务端标注 SVG 层（DOMParser 解析后仅采纳 SVG 节点白名单，不用 innerHTML 直插）；标注模式点击/拖拽创建图钉/矩形，几何候选可绑定为 subject；评论、agent 状态流转（open/fixed-pending-review）、删除、走查包导出导入。截图比例不一致时隐藏覆盖层并提示，不虚构坐标。
- 人工复核受信入口：Inspector 新增 `POST /api/review-verify`（仅装配 reviews 服务时存在），固定 user 身份、要求关联证据并携带当前 revision；CLI/MCP 工具入口不变，agent 置 verified 仍被 E_REVIEW_ACTOR 拒绝。本机 loopback 同源即当前信任边界，无身份认证。
- 验证：`pnpm typecheck && pnpm build`、`pnpm test` 全量 44 项（新增 `test/review-ui.test.ts` 2 项：页面/资产/工具、agent 拒绝、user 复核通过、错误参数与跨源 403、其他装配不暴露该入口）。有头浏览器（Playwright）实例验收：种子证据含 PNG 与既有走查，加载 before 证据显示标注层与列表；创建图钉+矩形标注、绑定 Button 候选、评论（rev 2）、人工复核置 verified 并显示 user 复验记录与证据关联；控制台 0 error/0 warn，验证后已关闭浏览器与服务。修复验证中发现的两处问题：`#draft[hidden]` 被 display:grid 覆盖、复核响应按包装对象解析。
- 剩余：多标签/世界画布/泳道、设备墙、移动端布局、带认证的人工入口、截图烧录/裁剪、录制时间锚均未实现；自动进位 P20 后续批次。

### P22 · 自动化 locator/断言/fixtures（离线实例通过）

- 从原 `@ali/coowise-automation` 迁入轮询内核（poll：至少一次、超时抛最后原因、attempt 异常致命）、LocatorError（携带候选）、trace 内核（MemoryTraceSink + 计时 step runner，running→passed/failed 事件）到 `src/adapters/automation/`，纯算法库、不依赖运行时。
- Locator 适配 Facet Selector AST：getByTestId/Role/Text/Type/Label/Placeholder 链式构造（descendant 组合）、filter（hasText/hasNotText/has/hasNot/state）、and/or、nth/first/last/pick；strict 解析多于一个抛 E_LOCATOR_STRICT 并列出候选，未命中 E_LOCATOR_NO_MATCH；可见性只按已证明 localHidden 判定，未知不当隐藏。waitFor/waitForHidden 轮询，strict 违规致命不重试。
- 轮询断言 `expect(locator)`（web-first 风格）：toBeVisible/toBeHidden/toBeEnabled/toBeDisabled/toBeFocused/toHaveText/toContainText/toHaveValue/toHaveCount（含 eq/gte/lte/gt/lt），`.not` 取反；状态未知（null）判未满足，不当真值。
- `src/testing/index.ts` vitest harness `createFacetHarness`：复用 agentProfile 同一装配；`evidenceScreen(id)` 离线绑定固定证据（断言/查询），live `screen()` 每次重新捕获并把 tap/fill 等经 actions 契约派发（创建任务、claim/续租、requestId 每次唯一、排队如实抛错）；`harness.step` 自定义步骤入 trace，stop() 写 `automation/trace-*.json` 报告（目录名非 UUID，不干扰证据存储扫描）。离线 Screen 无动作后端，调用明确报 E_AUTOMATION_NO_BACKEND。
- 验证：`pnpm typecheck && pnpm build`、`pnpm test` 全量 46 项（新增 `test/automation.test.ts` 2 项：strict/过滤/nth/or/可见性事实/超时文案/离线动作拒绝；断言集含取反与未知状态、trace 报告落盘）。live 动作、租约桥接与真实设备断言未验证；Playwright adapter、失败证据自动归档、录制转测试代码待后续批次。

### K1 · 在途任务排空（实例通过）

- PluginContext 新增 `task(label, body)`：插件把在途工作登记到运行时；body 收到独立 AbortSignal（卸载开始即中止）。卸载顺序为插件自身 effect（LIFO）先释放资源，随后 drain effect 中止全部在途任务并等待 settle，之后 fiber 才宣告 stopped；`setEnabled` 返回即代表任务已收口。
- 卸载中拒绝新任务（沿用服务失效检查）；任务失败只传播给调用方，不阻塞卸载；再启用守卫同时检查残留资源与残留任务。运行时快照每插件新增 `inFlight` 标签列表，诊断可回答"哪些工作尚未排空"。
- 验证：`pnpm typecheck && pnpm build`、`pnpm test` 全量 48 项（host 测试新增 2 项：中止后收尾才宣告 disabled、任务失败传播不阻塞卸载）。调用信封（跨插件调用身份/期限）、多作用域与跨进程边界仍是 K1 剩余范围。

### K1 · 调用信封 ctx.call（实例通过）

- PluginContext 新增 `call(ref, method, args, options?)`：跨插件服务调用统一信封——声明依赖检查与实例失效守卫沿 use 语义；每次调用分配 callId，`call →/returned/failed (耗时)` 进入运行时事件日志（有限 100 条），诊断可回答「谁调了什么、何时失败」。结果与错误语义与直接调用完全一致；`timeoutMs` 有界等待（Promise.race 语义，只结束等待不中断服务内部工作，计时器清理），不设置时透传原 Promise。非函数成员/未声明依赖/非法 timeout 明确拒绝。
- 实现采用宽松方法签名（string + unknown[]，运行时校验函数成员）——TypeScript 无法从映射键证明函数性，诚实记录；测试覆盖同步/异步/失败/超时/日志事件/提供者停用后失效守卫。
- 验证：`pnpm typecheck && pnpm build`、`pnpm test` 全量 70 项（host 新增 1 项调用信封语义）。多作用域与跨进程边界仍是 K1 剩余范围。

### P10 · 设备重启与唤醒序列命令级验证

- DeviceOperation 新增 `reboot`：Android `adb reboot`、Harmony `hdc shell reboot`；Simulator 与真机 iOS 明确拒绝（E_DEVICE_UNSUPPORTED）。重启是破坏性写入：工具沿用 task/lease 校验、无自动重试；命令发出后设备离线属预期，acknowledged 不代表已重新可用。
- 新增 `test/device-management.test.ts`（4 项命令级 fixture）：reboot 两端 argv、Simulator 拒绝；唤醒序列回归——锁屏且可无凭据清除时 keyevent 224 → dumpsys window → dumpsys trust → wm dismiss-keyguard → 复读，需凭据时只发 224 并如实回 keyguardCleared: false；旋转命令对；Harmony 未知显示状态拒绝切换且零写入。
- 验证：`pnpm typecheck && pnpm build`、`pnpm test` 全量 52 项。无设备实例；折叠（依赖 iOS coredevice/companion）、窗口列举、TV 专项按键仍待迁移。

### P16 · 受控 exec 逃生舱（命令级验证）

- 从原 gateway device-exec 迁入 argv 校验（非空/≤64/字符串/无 NUL/≤4096）与只读判定：只认 `shell <只读二进制>` 形状（dumpsys/getprop/ls 等 + pm list/path、settings get、bm dump 白名单子命令），任何 shell 元字符一律拒——host 侧 execFile 不过 shell 不代表设备端 sh 不解释。误判代价是把只读拼成 `dumpsys battery; reboot`，默认拒。
- `facet_<platform>_exec`（--control 装配）：argv 直传平台工具，host 补设备寻址（`resolvedArgv` 审计回显，不含二进制路径）；只读形态免 task/lease（占用者不因读一行版本号被拒），非只读与 perform 同一使用权门（guard/lease 目标/到期/可见性/Harmony 探针）。非 0 退出按设备侧事实返回 exitCode/stderr，不当调用失败；受限执行器 4 MiB 超限整体报错（与旧仓截断+标志不同，如实记录）。timeout 1000..120000ms。
- 验证：`pnpm typecheck && pnpm build`、`pnpm test` 全量 53 项（device-management 新增 1 项：只读判定 8 组正反例、argv 校验 5 组、三平台 resolvedArgv）。无设备实例；定位（geo）、其余平台诊断待迁。

### P09 · iOS 真机 App 管理（go-ios 通道）

- 新增 `facet.device-management.ios-usb` 契约与独立插件：`perform` 支持 launch（`go-ios launch`）、stop（`kill`）、uninstall、install（.ipa ≤1 GiB，暂存+SHA-256 复用现有 prepareOperation）；电源/旋转/重启明确拒绝。App 列表与原实现同范围未提供，如实拒绝而不是返回空列表。写入走与三平台同一使用权门（guard/lease 目标/到期/USB 可见性）；失败不重试，非 0 退出/发送后失败按 unknown。
- launch 失败归因迁自原实现：go-ios 原样输出主干常是 deviceprocesscontrolservice 域码，最常见的可修复成因是设备未信任签名证书；措辞保持「疑似」并指向设备侧路径，不冒充结论。与原实现的差异如实记录：未实现 userspace tunnel 自动重建（无该设施），tunnel 类失败直接报错。
- `facet_ios_usb_exec`：go-ios 无 shell 只读形态，exec 一律要求 task 与 lease；argv 校验与 resolvedArgv 审计同三平台。target 工具不重复注册（诊断插件已以同名提供同一 authorityTarget 语义）。
- 验证：`pnpm typecheck && pnpm build`、`pnpm test` 全量 55 项（新增 2 项：.ipa 暂存/哈希/制品拒绝；--platform-tools+--control 装配下 ios-usb 工具注册与 schema 含 ios-usb，激活不触碰设备）。无真机实例；远程包源与真机 App 列表待迁。

### P08 · ADB server ACK 失败当场取证

- 从原 gateway adb-server-diagnostics 迁入：adb server "didn't ACK" 失败的那一刻取走证据——客户端自报 `Full server startup log:` 的尾部（8 KiB 有界；它在系统 tmpdir、事后必被清）、5037 监听者（lsof）、本客户端版本（与监听者对质）。只添证据、不改行为、不做恢复；取证自身全部吞异常带超时，失败只缺项。
- 接线：Android inventory 失败把证据挂进 FacetError details（`adbServerAck`），失败 code/message 保持原样；doctor 失败经 `PlatformDoctor.evidence` 返回（契约新增可选字段）。与原实现的差异如实记录：lsof 失败（无输出或非 0）一律降级为空数组，Facet 受限执行器不保留失败时的部分输出。
- 空日志文件是线索（server 连一行都没写就死了）记为 `(empty)`；没自报路径与读不到互斥区分。
- 验证：`pnpm typecheck && pnpm build`、`pnpm test` 全量 59 项（新增 4 项：路径提取、lsof 解析、取证永不抛与降级语义、有界尾部读取）。真实 ACK 失败场景未复现实例；配对与 SDK 发现仍待迁。

### P14 · 媒体帧→MP4 视频封装（本机 ffmpeg 实例通过）

- 迁入原 recording-muxer 的命令构造语义为 `facet_video_package` 离线工具：读取 `facet_media_capture` 证据的 `media.json` 与帧资产，H.264 原始流直通 remux（`-c copy` 不重编码），JPEG 按相邻采集时刻差构造 concat 清单重编码为 H.264（`-fps_mode vfr`——ffmpeg 9 已移除 `-vsync`，如实适配；奇数尺寸 pad 到偶数）。混合 codec、缺 media.json、缺资产、坏 JSON 明确拒绝。
- 输出新证据复用原快照保持自包含：`video.mp4`（≤64 MiB、ftyp 校验）+ `package.json`（facet.video.v1：来源证据/快照、codec、fps、帧数、时长及 durationSource——帧时间戳或帧数/fps，不冒充）。ffmpeg 由受限执行器管理（取消/超时/卸载排空），定位走 PATH 或 FACET_FFMPEG_BIN；无 ffmpeg 明确报 E_FFMPEG_MISSING。封装不修复丢帧/乱序。
- 验证：`pnpm typecheck && pnpm build`、`pnpm test` 全量 62 项（新增 3 项：argv/concat 节奏与转义/索引校验；本机 ffmpeg 实例——lavfi 生成红绿蓝 JPEG 帧封装出可二次解码的 MP4 证据并核对 manifest 时长 800ms；testsrc H.264 基本流直通 remux 成 MP4）。抽帧标注、逐步快照合包、录制视频时间锚仍待迁；真实设备采集流的封装未验证。

### P14 · 视频按时刻抽帧（本机 ffmpeg 实例通过）

- `facet_video_frame`：从 facet_video_package 生成的视频证据抽一帧保存为新自包含证据（frame.jpg + frame.json，记录请求时刻与来源链）。语义如实定义为 **atMs 起首个可解码帧**（ffmpeg `-ss` 输入侧 seek 对齐帧时间戳，非显示时刻区间；工具描述写明）。atMs 超出 manifest.durationMs 提前拒绝并如实报告；无帧可解（静止流）报 E_VIDEO_FRAME，不冒充片头帧。JPEG magic 校验输出；ffmpeg 走同一受限执行器与定位。
- 验证：`pnpm typecheck && pnpm build`、`pnpm test` 全量 63 项（video-package 测试新增抽帧实例：红/绿/蓝三时刻抽帧并解码中心像素验证通道主导性——编解码往返存在 range 损耗〔绿通道衰减至 ~129〕，验证的是抽到正确时刻的帧而非无损色彩；超时长拒绝与非视频证据拒绝）。帧上标注、逐步快照合包待迁。

### P23 · 外部插件登记目录与审批状态机（起步）

- 迁入原 PluginCatalog/PluginGrantStore 的登记与审批语义（合并为单一 catalog.json）：`pluginRegistry` 契约与 `builtin.plugin-registry` 插件——register（本地目录必须存在，只 stat 不读内容；同 id 新版本视为升级并清空审批、旧版本入 ≤20 条历史，同版本同路径幂等）、approve（带备注与时间）、setEnabled（未审批拒绝启用）、rollback（回上一登记版本并要求重新审批，旧目录不存在/无历史明确拒绝）、remove。
- catalog.json 经 tmp+rename 原子写、DirectoryLock 串行化跨进程写（与证据/走查同锁语义）；损坏 catalog 明确失败不清空重建；条目结构逐字段校验。id 限定 `external.<name>` 与内置前缀区分。**只登记不装载**：外部代码的加载、懒激活、Panel/overlay、secret/fetch 属后续批次，本插件不读取或执行任何外部内容。
- 工具：facet_plugin_list/get/register/approve/enable/rollback/remove；CLI `--plugin-dir DIR`（默认 `~/.facet/plugins`）。
- 验证：`pnpm typecheck && pnpm build`、`pnpm test` 全量 65 项（新增 2 项：完整状态机〔审批门/升级历史/幂等/回滚/工具入口〕；坏 id/version/missing path 拒绝、双实例共享目录互见写入、损坏 catalog 拒绝）；CLI 冒烟 `facet tools/call --plugin-dir` 通过。

### P23 · 外部插件装载（真实模块实例通过）

- RuntimeControl 新增 `mount(definition)`：与构造期同一校验（重复 id/服务提供者、依赖环），失败回滚插入不留幻影记录；入队与 setEnabled 同一串行通道，挂载后即启用。`builtin.external-plugins` 受信装载器：读取登记目录下 `facet-plugin.js` 的 default 导出，校验 PluginDefinition 形状（id 与登记一致、title/description、provides/requires 为 `facet.*` 服务引用、load 函数）后经 mount 装载；未审批/未启用/模块导入失败/形状不符明确拒绝。`facet_plugin_load` 工具同语义。
- **信任边界如实声明**：外部代码与内置插件同进程同级信任（无 OS 沙箱），装载即执行其 load/activate；从登记移除不卸载已装载实例（卸载走运行态控制）。懒激活、按能力声明挂载、低信任隔离属后续。
- 验证：`pnpm typecheck && pnpm build`、`pnpm test` 全量 71 项（新增 1 项：真实动态导入外部模块——登记→审批→启用→装载后快照 active 且服务可调用；未审批/未启用/重复装载/坏模块拒绝且不留幻影记录）。

### P24 · 远程工具客户端（双进程实例通过）

- `builtin.remote-client` 插件：提供 CommandLine 服务（tools/call），把远端 device-host（Inspector HTTP 面的 `/api/tools`）当作本进程工具来源——列表与调用原样转发，结果/错误语义同本地（E_TOOL_UNAVAILABLE/E_EVIDENCE_ID 等原样透传）；传输失败直接抛出（E_REMOTE_HOST 或网络错误），不冒充工具结果。URL 要求无凭据 http(s)；timeout 1..120000ms（远端另有请求超时上限，如实记录）。CLI `--remote-url URL`（remote-client 装配：无本地插件、无 mcp）。CommandLine.tools 契约放宽为可返回 Promise（远程拉取；本地目录不受影响）。
- 无认证与所有权协商——Inspector 现有同源/loopback 守卫是当前唯一边界；跨主机共享、Hub/relay、认证与所有权属后续批次。
- 验证：`pnpm typecheck && pnpm build`、`pnpm test` 全量 72 项（新增 1 项双运行时 loopback 实例：host 存证→client 列表/加载/远端错误转发/坏 timeout/凭据 URL 拒绝/主机关闭后传输失败抛出）；真实双进程 CLI 冒烟（`facet tools/call --remote-url http://127.0.0.1:49195` 转发 device-inspector 主进程）通过。

### P18 · 走查录制时间锚（实例通过）

- `facet_review_anchor` / `facet_review_anchor_remove`：把一条走查关联到 facet_video_package 视频证据的某一时刻，经 reviews 契约的受信 `setExtension` 写入独占槽 `ext['facet.recording']`（videoEvidenceId+atMs+snapshotId+可选 note）。工具不能伪造任意扩展命名空间——槽名固定，值的形状（视频证据存在、为视频包、atMs 在 manifest.durationMs 内）由插件写入前校验；revision 冲突按走查既有语义拒绝。
- 锚是关联声明不是事实断言：抽帧/核验用 facet_video_frame；走查导出包含 ext（随记录序列化）。
- 验证：`pnpm typecheck && pnpm build`、`pnpm test` 全量 66 项（新增 1 项：构造视频包证据→设锚/时长越界拒绝/非视频证据拒绝/旧 revision 冲突/读取/移除后 ext 清空）。截图烧录/裁剪依赖图像合成（原实现用 sharp，Facet 未引入），后续批次再定方案。

### P20 · 走查界面录制时间锚与抽帧查看（浏览器实例通过）

- 走查详情面板渲染 `ext['facet.recording']` 锚：视频证据短 ID、时刻与备注；「抽帧查看」调用 facet_video_frame 抽取该时刻实际帧并经 facet_evidence_asset 以 data URL 内联显示，抽取失败如实报错不静默。锚是关联声明，界面注明实际画面来自抽帧而非声明本身。review.html 增加空 favicon 声明消除 404 噪声。
- 有头浏览器（Playwright）实例验收：ffmpeg lavfi 生成红绿蓝三段 800ms 真视频封为视频证据，走查锚定 600ms；页面选中走查后锚区显示（证据/时刻/备注），点击抽帧后内联 64×64 JPEG 且 canvas 中心像素为蓝（600ms 正确取到蓝帧）；验证后浏览器与服务器已关闭。全量 70 项测试通过（界面行为无新增 vitest 项，浏览器实例为验证等级）。
- 剩余：锚的创建入口仍在 CLI/MCP（界面创建需视频证据选择器，后置）；多标签/画布/泳道、设备墙、移动端布局未迁。

### P18 · 截图烧录与按走查裁剪（像素级实例通过）

- 引入 sharp（原实现同类依赖）作为图像合成底座。`facet_review_burn`：把证据全部走查的 SVG 标注层经 density=72×scale 光栅化对齐物理像素后烧进截图，保存为新的自包含证据（burned.png + burn.json，复用原快照；原图不动）；无走查明确拒绝；截图与快照宽高比不一致（>0.5%）拒绝，不发明坐标映射；光栅化后尺寸核对防错位。`facet_review_crop`：按走查形状逻辑外接框 + padding（默认 40、0..512）裁剪，物理像素整数化并钳制边界，裁剪框在 crop.json 回显；跨证据走查拒绝。
- 形状外接框（shapeBounds）：pin/text 取点、rect/ellipse 取框、arrow 取两端、freehand 取点集——与走查几何建议同口径。
- 验证：`pnpm typecheck && pnpm build`、`pnpm test` 全量 75 项（新增 2 项：1x 像素级〔烧录边框像素被标注覆盖、中心保持原色、裁剪尺寸/像素、无截图/无走查/比例不符/跨证据拒绝〕；2x retina〔逻辑→物理 density 对齐、shapeBounds 三形状〕）。真机截图未验证；Web 界面烧录入口后置。

### P11 · 截图取色（像素级实例通过）

- `facet_pixel_color`：按 screen-logical 坐标采样证据截图的实际像素（sharp extract+raw），可选 radius（1..8，(2r-1)² 平均，边界钳制）返回 rgb/hex 与物理像素坐标、scale、来源资产。语义如实：返回的是渲染结果采样，不是语义颜色声明；坐标越界/无截图/截图与快照比例不一致（>0.5%）明确拒绝，不发明坐标映射。
- 验证：`pnpm typecheck && pnpm build`、`pnpm test` 全量 76 项（新增 1 项：scale 1/2 精确采样、radius 平均〔纯色不变 25 采样、半分图跨界混合 R/B 非零 G 恒零〕、越界/无截图/比例不符拒绝）。遮挡/输入命中与其余视觉语义仍待实现。

### P25 · 版本目录与升级预检（loopback 实例通过）

- 从原 protocol release-catalog/ReleaseCatalogClient 迁入收窄版本：纯算法（semver+beta 序号比较——正式版>beta、带 commit sha 的源码构建不可比；目录严格解析——draft 不得发布、版本不重复、字段逐项校验；更新选择——渠道匹配〔beta 渠道可见 stable〕、ready only、requirements 过滤〔平台/Node 最低版不满足则不推荐但 available 照实〕）+ 目录传输语义（HTTPS 或 loopback HTTP、无凭据、5s 超时、4 MiB 上限、TTL 5 分钟、在途去重、失败 30 秒退避且 force 不越过退避）。
- `facet_upgrade_check`：目录 URL 显式传入或 FACET_RELEASE_CATALOG_URL；不可比版本如实标注「没法判断」（currentVersionComparable false + available null），不冒充「没有新版」。**只读声明**：不下载、不安装、不执行目录内容。原实现的 npm 包名单/companionApps/devicePayloads 等旧仓专有字段未迁。
- 验证：`pnpm typecheck && pnpm build`、`pnpm test` 全量 69 项（新增 3 项：版本比较/选择/解析拒绝 20+ 断言；loopback 目录实例〔URL 校验含凭据与非 loopback HTTP 拒绝、available/recommended、TTL 内零重复请求、不可比标注〕；失败路径〔500 记录 error、fresh false、退避内 force 亦不发请求〕）。依赖准备/维护恢复/主机升级/guides 待迁；真实发布目录未接入。

### P25 · 依赖就绪聚合检查（本机实例通过）

- `facet_dependencies`：聚合本机工具探针——node（execPath+版本）、adb/hdc/simctl/go-ios/ffmpeg（复用各自 find*Binary 定位 + 版本命令，受限执行器管理 8s 超时）。每项带 requiredFor 说明支撑的 Facet 能力；单项失败降级为 available:false+error，不让整份报告失败；工具就绪不等于设备或 SDK 就绪。版本命令只读（`adb version` 不启动 daemon、不触碰设备）。
- 验证：`pnpm typecheck && pnpm build`、`pnpm test` 全量 73 项（新增 1 项：六项结构〔requiredFor/available 与 error 互斥、可用项带 executable〕、node 版本核对、本机 ffmpeg 探针可用带版本——与本机事实一致）。维护/恢复/主机升级/guides 待迁。

### P20 / P21 · 世界画布、工作区与 ACP Agent 接入（待统一产品验证）

- 迁入世界画布的分数索引、泳道/设备槽/证据项和原子 op 模型；独立 canvas 插件按 revision 更新、operationId 有界去重、目录锁内原子落盘。新增 `facet_canvas_*` 工具，删除画布不删除证据。
- 新增工作区插件：realpath/symlink 根边界、1 MiB 文本读写、SHA-256 并发保护、有界目录清单、Git status/diff。写入采用同目录临时文件原子替换，不允许越过显式 `--workspace`。
- 新增外部 ACP Agent 插件：从 `agents.json` 读取命令描述，支持最多四个并行会话、NDJSON 转录、取消/关闭与 read-only/workspace-write/full 档位；ACP 文件与终端能力均受工作区和档位约束。full 才开放终端与权限批准，进程/终端归插件生命周期清理。
- 本批按用户指示只执行 `pnpm typecheck`，未跑测试、真实 Agent、浏览器、设备或全量回归。Agent 提问/人工审批界面、会话恢复和完整工作台视觉交互仍待统一验收与补齐。

### P20 / P23–P25 · 工作台、插件宿主、远程主机与运维（待统一产品验证）

- 新增 `workbench` profile：Canvas、Workspace、Agents、Devices、Plugins 五个响应式页签，复用同一工具目录展示画布/证据、Git 状态与 diff、ACP 会话、按需平台设备清单、外部插件/Surface/指南；界面不私自直连平台实现。
- 插件宿主资源按 `facet-plugin.json` 权限提供 1 MiB 私有 KV、macOS Keychain 或只读挂载 secret、HTTPS allowlist fetch 及 Panel/overlay 声明。业务实现继续外置；当前 Node 插件仍是受信同进程代码，不宣称 OS 沙箱。
- `device-host` 使用同一 profile 组合设备插件并导出工具目录；非 loopback 监听必须配置 bearer token。远程 CLI 与 MCP 都可携带 token 转发工具调用；Hub/relay 不进入 Core。
- 新增内置 guides 与数据目录维护契约：备份有文件数/展开大小/压缩大小上限；恢复只校验并展开到隔离暂存目录，需停服务后人工切换，不在运行中覆盖活数据。
- 本批按用户指示只执行 `pnpm typecheck`，未跑测试、浏览器、双机、设备或恢复演练。远程工作台目前不提供浏览器 token 注入，远程形态以 CLI/MCP 为主。

### P07–P17 / P22 · 通用设备与自动化长尾收口（代码已接线，待统一验证）

- 动作结果新增 actionability 证据：双帧稳定、可见、启用、遮挡、事件接收、可编辑、焦点、清空与派发均保留 `true / false / unknown`，查询和动作不拿缺失值补结论。
- 四端平台增加按 serial readiness；公开 HTTPS 包源使用必填 SHA-256 和内容寻址缓存，拒绝私网地址与元数据越界路径。私有制品库仍通过外部插件接入。
- 新增最长 60 秒的轮询媒体会话、有界音视频/触点缓冲、录制逐步证据、Vitest/Playwright/standalone 代码候选和 runner 无关 Playwright fixture。
- 三端持久日志支持轮转、marker、游标回读与 ZIP 导出；iOS USB 增加定位模拟/重置；SDK 调试增加带宿主 TTL 回收的 touch visualizer、window secure bypass 与 console capture。
- 本批按用户指示只执行 `pnpm typecheck`，未跑单测、build、浏览器、真实设备、真实网络下载、Playwright runner 或恢复演练。K1 多作用域/通用服务 RPC 是内核演进项；专用平台驱动与业务能力继续作为外部插件，不算 Core 迁移缺口。
