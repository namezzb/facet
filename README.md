# Facet

插件化设备研发工具：Agent / CLI 为主，Web Inspector 按需接入。

**面向开发者和 Agent 的移动端 UI 检查工具。** Facet 将开发版 App 的原生视图树、节点属性、屏幕几何和截图保存为可以离线回读的证据。Agent 经 MCP / CLI 定位界面元素，开发者在 Web Inspector 中复核同一份记录，并可通过走查标注和证据 ZIP 交接问题。

Facet is a mobile UI inspection toolkit for developers and agents. It exposes a shared view of native UI trees and screenshots through MCP, a CLI, and a browser inspector.

- **已验证链路** · iOS 模拟器 Demo 的只读采集、节点查询、Web 检查、离线回读和证据 ZIP 往返已有实例记录。
- **平台进度** · Android / HarmonyOS 观测适配已接入，真端验收待完成。受控动作、回放和工作台按各自的验证记录确认覆盖。
- **项目导览** · [Mobile UI Inspection](docs/mobile-ui-inspection.md) 介绍检查流程、可复核证据和拟议的 Grok 实验。

当前正在逐项实现 [新架构](ARCHITECTURE.md)，完整范围和验收证据见 [PROGRESS.md](PROGRESS.md)。功能状态以该清单为准，示例插件不代表真实设备能力已经完成。

```bash
pnpm install --frozen-lockfile
pnpm build
scripts/start.sh          # 独立运行态；默认 http://127.0.0.1:49191
scripts/start.sh --status
scripts/start.sh --stop
pnpm smoke               # 实际启动实例，验证依赖停用/恢复，再退出
```

验证：`pnpm typecheck`，`pnpm test`。内核无设备、HTTP、Gateway 或业务依赖；能力由插件提供，装配位于 `src/profiles.ts`。

本仓从 前序设计的运行骨架独立建立。保留通用能力，业务实现外置；不依赖原仓运行时或共享 Gateway。运行数据 `.run/` 不入库，当前 Node 插件为受信代码。

已接入 SDK 连接与三端观测适配（iOS 有既有实例证据；Android/Harmony 新接线待验证）：

```bash
node scripts/smoke-sdk.mjs --url ws://127.0.0.1:47300 --app YOUR_APP_ID
```

证据插件实例验证（真实截图与树、离线回读、ZIP 往返）：

```bash
node scripts/smoke-evidence.mjs --url ws://127.0.0.1:47300 --app YOUR_APP_ID
```

直接使用 CLI（默认保存到 `~/.facet/evidence`，可用 `--data-dir` 隔离）：

```bash
pnpm facet tools
pnpm facet capture --sdk-url ws://127.0.0.1:47300 --app YOUR_APP_ID
pnpm facet call facet_evidence_list
pnpm facet call facet_query --input '{"id":"EVIDENCE_ID","selector":{"op":"all"},"limit":20}'
pnpm facet mcp --sdk-url ws://127.0.0.1:47300
```

工作区、世界画布与外部 ACP Agent 按需装配：

```bash
pnpm facet --workspace /ABSOLUTE/PROJECT tools
pnpm facet --workspace /ABSOLUTE/PROJECT call facet_workspace_status
pnpm facet --workspace /ABSOLUTE/PROJECT call facet_canvas_list
pnpm facet --workspace /ABSOLUTE/PROJECT --agents-config ~/.facet/agents.json call facet_agent_list
```

`agents.json` 使用 `{ "agents": [{ "id", "title", "command", "args", "envAllowlist" }] }`。Agent 会话分为 `read-only`、`workspace-write`、`full`；只有 full 开放终端和 ACP 权限批准。工作区根是文件、diff 与 Agent cwd 的共同边界。

统一轻量工作台按需加载，同一页面组合画布、工作区、Agent、设备清单和插件运维：

```bash
scripts/start.sh --profile workbench --workspace /ABSOLUTE/PROJECT --platform-tools
```

远程设备主机不依赖 Hub/relay；非 loopback 监听必须显式设置 API token，客户端通过同一工具契约访问：

```bash
node dist/main.js --profile device-host --bind 0.0.0.0 --port 49191 --auth-token "$FACET_HOST_TOKEN" --platform-tools --control
pnpm facet --remote-url http://HOST:49191 --remote-token "$FACET_HOST_TOKEN" tools
pnpm facet --remote-url http://HOST:49191 --remote-token "$FACET_HOST_TOKEN" mcp
```

外部插件登记、审批和装载后，可按 manifest 权限使用私有 KV、secret 与 HTTPS fetch，并向工作台声明 Panel/overlay。当前插件是受信同进程代码；业务绑定实现放在外部插件目录。

```bash
pnpm facet call facet_plugin_surfaces
pnpm facet call facet_guides
pnpm facet call facet_maintenance_backup
```

恢复工具只把备份展开到隔离暂存目录并生成 `RESTORE.json`，不会在运行中覆盖当前数据。

MCP 客户端使用 `node /ABSOLUTE/PATH/facet/dist/cli.js mcp` 作为 command/args；不传 `--sdk-url` 即离线模式。stdout 只输出协议或结构化结果；日志走 stderr。`--pretty` 用于 CLI 人工阅读。

真实设备检查器（复用 CLI/MCP 的证据与查询契约）：

```bash
scripts/start.sh --profile device-inspector --sdk-url ws://127.0.0.1:47300 --app YOUR_APP_ID
scripts/start.sh --restart   # 复用上次装配与数据目录
```

首页显示树、截图、节点属性与证据历史；`/runtime` 管理插件。停用 SDK 不影响离线证据读取。首次不传 SDK URL 可启动离线检查器。

离线走查界面（无设备连接，`offline-review` 装配）：

```bash
scripts/start.sh --profile offline-review --data-dir DIR
```

页面回读证据并叠加标注 SVG 层：标注模式支持点击/拖拽创建图钉与矩形、绑定几何候选节点、评论与状态流转；人工复核走本机受信入口以 user 身份记录，CLI/MCP 工具仍固定 agent；支持走查包导入导出。

设计 Token catalog 外接（`--design-catalog` 指向目录，`catalog.json` 为默认、`*.catalog.json` 文件名为版本标签）：

```bash
pnpm facet --design-catalog DIR call facet_design_tokens_catalog --input '{"id":"EVIDENCE_ID"}'
```

未指定该目录时不装配 catalog provider 与对应工具，离线基础能力不受影响。

在 Vitest 用例中驱动同一装配（P22 自动化 harness）：

```ts
import { createFacetHarness, expect } from 'facet/src/testing/index.js';

const harness = await createFacetHarness({ directory: './.run/e2e', sdkUrl: 'ws://127.0.0.1:47300' });
const save = harness.screen().getByTestId('save');
await expect(save).toBeVisible();
await save.tap();
await harness.stop();  // 释放租约、关闭任务，trace 报告写入 directory/automation/
```

离线断言用 `harness.evidenceScreen(id)` 绑定既有证据；`expect(locator)` 支持 `.not` 取反与轮询超时。

使用权由独立插件提供；`--control` 可在设备离线时管理任务：

```bash
pnpm facet --control call facet_task_create --input '{"label":"my-task"}'
pnpm facet --control tools
```

创建任务返回私密 `proof`；claim/renew/release 携带该 proof 和授予的 lease。结束时调用 `facet_task_close`，否则按 TTL 回收。默认机器级目录 `~/.facet/control`；只有使用同一目录的 Facet 进程互斥，原生 SDK / 远端 fence 仍待迁移。

当前快速迁移批次已接入以下代码，**尚未统一实例验证**：

- 受控输入与动作：`facet_input`、`facet_action`、`facet_wait`。
- 离线分析：`facet_spacing`、`facet_associated`、`facet_visual`、`facet_diff`、`facet_design_tokens`。
- SDK 扩展：`facet_sdk_read`、`facet_capabilities`、`facet_capability_invoke`。
- 媒体与事件：`facet_media_capture` 保存短时 JPEG/H.264 原始帧证据；`facet_events` 查询当前连接的有界事件缓冲。
- 轮询媒体：`facet_media_session_start/poll/stop` 有界保留 JPEG/H.264/Opus 与触点事件，供轻量页面或 Agent 连续读取。
- 录制与回放：`facet_record_events`、`facet_record_timeline`、`facet_replay_export`、`facet_replay`。
- 自动化交付：录制可选逐步快照，`facet_record_codegen` 生成 Vitest/Playwright/standalone 候选；`src/testing/playwright.ts` 提供 runner 无关 fixture。
- 四端原生源码与业务扩展边界：[sdk/README.md](sdk/README.md)。
- 按需设备发现：`--platform-tools` 加载 Android / Harmony / iOS Simulator / iOS 真机的清单与 doctor 插件；默认无轮询。
- 系统日志与诊断：三端按 App 采集日志；iOS 真机进程/崩溃报告通过独立插件提供。
- 持久日志：`facet_<平台>_logs_start/mark/read/stop/export` 提供轮转、marker、游标回读与 ZIP。
- 离线走查：`facet_review_*` 提供标注、评论、状态/复验关联与完整证据包。
- 临时调试：`facet_debug_status` / `facet_debug_control`，双端 App watcher/设计模式与 iOS popup shield。
- 文件：按平台提供 `files_scopes` / `files_list`，加 `--control` 后提供 `files_transfer`。
- 安装包源：`facet_package_fetch` 按必填 SHA-256 缓存公开 HTTPS APK/HAP/IPA；私有源保持业务插件化。

`facet_action` 的 sessionId 可省略，绑定本次 CLI/MCP 连接；requestId 必填，重复请求不重新执行。动作需先创建 task，并对 `facet_target` 返回的 authorityTarget 取得 lease。`acknowledged` 是 SDK 回执；只有 fill/clear 读回一致才返回 `verified`。

```bash
pnpm facet --platform-tools call facet_android_devices
pnpm facet --platform-tools call facet_harmony_doctor
pnpm facet --platform-tools call facet_ios_simulator_devices
```

清单只描述平台可见性，尚不自动建 SDK 转发或证明设备空闲；HDC 未探测授权时保留 unknown。这些新入口待统一实例验证。

App 管理同样按需加载：

```bash
pnpm facet --platform-tools call facet_android_apps --input '{"target":{"platform":"android","serial":"DEVICE_SERIAL"}}'
pnpm facet --platform-tools --control tools
```

三个平台均提供 `facet_<平台>_target` / `apps`；加 `--control` 后提供 `manage`，接收 install/launch/stop/uninstall 和平台支持的 wake/sleep/rotate。先用 `target` 的 authorityTarget 取得 lease，再把 task/lease/target/operation 交给 manage。安装支持本地 APK/HAP 或已解包的 Simulator `.app`，文件可附 SHA-256。

当前租约按明确的平台 serial 仲裁，尚未与 SDK 自报 ID、USB/网络别名归并；不能宣称所有连接共享同一物理设备租约。新命令待设备验证，acknowledged 仅表示命令返回；发送后失败保留 unknown，无自动重试或请求去重。

媒体采集需 SDK 的 task/lease，默认 2 秒、最多 30 帧/8 MiB。可调整 durationMs/configuration/maxFrames/maxBytes；结束后尝试 stopLiveView，返回 stopAcknowledged、实际 codec/backend 和缺帧计数。证据附件包含原始帧及 media.json。需要连续消费时使用轮询媒体会话，单会话最长 60 秒、保留最多 240 帧/64 MiB，调用方用游标增量读取并显式停止；这仍是有界会话，不是无限流服务。

交互录制被动接收 SDK 的 userInteraction，保存起始树和 recording.json，最多 60 秒/2000 步/2 MiB。只覆盖 SDK 实际上报的事件；零事件不证明没有交互。`captureSnapshots` 可选串行保存最多 20 个交互后证据；`facet_record_codegen` 只把稳定 selector 生成代码，坐标步骤留作 TODO。

`facet_replay` 需要 task/lease/requestId，接收明确的 `facet.replay.v1` 脚本，例如：

```json
{"schema":"facet.replay.v1","steps":[
  {"kind":"wait","selector":{"op":"match","by":"testId","value":"login"},"condition":"present"},
  {"kind":"action","selector":{"op":"match","by":"testId","value":"login"},"action":{"kind":"tap"}},
  {"kind":"assert","selector":{"op":"match","by":"text","value":"Welcome"},"count":1},
  {"kind":"snapshot","title":"after login"}
]}
```

执行顺序固定，首个失败/unknown 后跳过剩余步骤；requestId 在数据目录持久去重，进程中断不自动重放。assert 使用查询契约判定数量，未知状态不补默认值。`facet_replay_export` 返回待审阅候选，坐标单位、文本插入/替换和推断等待/断言需明确后再编写上述执行格式。

系统日志既可按次采集，也可启用当前进程拥有的持久轮转会话：

```bash
pnpm facet --platform-tools call facet_android_logs --input '{"target":{"platform":"android","serial":"DEVICE_SERIAL"},"bundleId":"your.app","durationMs":3000,"filter":{"minLevel":"warn"}}'
pnpm facet --platform-tools call facet_ios_usb_devices
```

`facet_harmony_logs` / `facet_ios_usb_logs` 使用同一契约，最多 60 秒/2000 条/4 MiB，返回原生级别、时间来源、实际过滤方式、退出与截断信息。当前按一次连接采集，没有跨进程重启监督；HiLog 年份/时区由主机推断。iOS 真机使用 PATH 中的 go-ios 或 `FACET_GO_IOS_BIN`，可传现有 tunnelInfoPort，不自动配对/建隧道/重启 App。

持久会话默认按 4 MiB 分段、总量最多 64 MiB，支持主机时间 marker、游标回读和 ZIP 导出。进程重启不会自动续采；远程上传由外部插件消费导出包。

iOS 真机还提供 `facet_ios_usb_processes` / `crashes`；原生格式未识别时返回原始输出。`--control` 另提供 `facet_ios_usb_crash_read`，先用 `facet_ios_usb_target` 的 authorityTarget 取得 lease。报告暂存后返回 base64 与 SHA-256（响应最多 8 MiB），调用结束清理。go-ios App 管理已覆盖 install/launch/stop/uninstall，App 列表明确返回 unsupported；Simulator 系统日志由后续平台插件提供。

文件能力同样通过 `--platform-tools` 加载，例如：

```bash
pnpm facet --platform-tools call facet_android_files_scopes
pnpm facet --platform-tools call facet_android_files_list --input '{"location":{"target":{"platform":"android","serial":"DEVICE_SERIAL"},"scope":"app-private","bundleId":"your.app","path":"files"}}'
```

`facet_<平台>_files_transfer` 接收 task/lease/location/operation。操作为 `{"kind":"pull"}`、`{"kind":"remove"}`，或 `{"kind":"push","source":{"path":"/absolute/local/file"},"sha256":"可选摘要"}`；source 也可用 `{"base64":"..."}`。单文件最多 32 MiB，pull 返回 base64 与 SHA-256；push 固定本地源后再传，摘要校验针对本地源，远端命令回执不等于 App 已加载文件。

Android 支持 app-data/app-private/external（私有目录要求 debuggable）；Harmony 仅 external；iOS 真机支持 App 容器 push/pull，list/remove 明确不支持。删除可递归作用于子目录，拒绝 scope 根和 `..`。scope 是逻辑路径与平台权限约束，尚未提供抵御恶意 symlink 的隔离。传输受平台 serial 租约保护，取消后尝试清理自有暂存；不会自动重试设备写入。原生传输阶段的磁盘硬配额、远程 upload 引用和 Simulator 文件能力仍待接入。


SDK 调试控制通过同一 CLI/MCP 接入，先读取实际支持范围：

```bash
pnpm facet --sdk-url ws://127.0.0.1:47300 call facet_debug_status
```

`facet_debug_control` 接收 task/lease，以及以下 operation 之一：

- `{"kind":"configure","feature":"watcher","config":{"enabled":true,"rules":[],"gateOnCommand":true},"ttlMs":30000}`：规则使用原生 watcher 的 `name/watch/action.tap` selector 格式；空规则不会处理弹窗。
- `{"kind":"configure","feature":"popupShield","config":{"enabled":true},"ttlMs":30000}`：仅 iOS，临时阻止权限请求和剪贴板读取。
- `{"kind":"release","feature":"watcher"}`：释放本 task/fence 的临时覆盖；popupShield 同理。
- `{"kind":"handleWatcher"}`：持有 watcher 租约时主动处理一次 App 内弹窗。
- `{"kind":"designMode","enabled":true,"ttlMs":30000}`：复用端侧设计模式租约；保持 MCP/检查器连接才能持续生效。
- `{"kind":"windowSecureBypass","enabled":true,"ttlMs":30000}`：临时切换 SDK 明确声明支持的安全窗口绕过。
- `{"kind":"touchVisualizer","config":{"enabled":true},"ttlMs":30000}`：临时开启 SDK 触点可视化。
- `{"kind":"consoleCapture","enabled":true,"ttlMs":30000}`：临时开启 SDK console 采集，日志仍通过只读 SDK 工具获取。

临时配置只在 App 内存中存在，TTL 最多 60 秒并按剩余主机租约收紧。watcher/popup/designMode 使用端侧租约；安全窗口、触点和 console 由宿主定时尽力复位，宿主或 SDK 提前断开时复位不保证成功。CLI 退出不会立即撤销覆盖，task close 也不是远程立即撤销；提前结束请在租约仍有效时 release。watcher 会点击 App 元素，已执行的点击不可撤销。当前没有原生跨主机 fence；系统进程弹窗 watcher 属设备插件，实际范围以 `facet_debug_status` 返回的方法为准。


离线走查可直接使用已保存证据：

```bash
pnpm facet call facet_review_create --input '{"requestId":"review-001","evidenceId":"EVIDENCE_UUID","text":"检查按钮间距","shape":{"kind":"rect","rect":{"x":10,"y":20,"w":80,"h":30}}}'
pnpm facet call facet_review_list
```

支持 pin/rect/ellipse/arrow/freehand/text 六种形状，坐标使用快照的 pt/dp/vp。可显式给 nodes，或由几何算法建议 subject/reference；测距可绑定节点边。`facet_review_get` 读取 revision，`facet_review_change` 按该版本编辑、评论或更新状态，竞争写入会报冲突。

CLI/MCP 固定按 Agent 身份工作，结论只能置 open/fixed-pending-review；execution 和 stale 独立。复验可关联另一份证据并记录结果声明，人工终审入口尚待接入。`facet_review_overlay` 返回独立 SVG 标注层；`facet_review_export` / `import` 交付标注、评论和原始/复验证据，重复导入保留本地版本。导入结论保留 imported 来源，未冒充本机验证。

走查会固定关联证据；删除走查不会自动删除或解除固定证据。若证据被显式删除，list 会报告缺失。普通 evidence_export 只导出证据；需要走查内容请用 review_export。当前尚无 Web 标注编辑、截图合成/裁剪和录制视频时间锚。
