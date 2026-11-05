# Facet

插件化设备研发工具：Agent / CLI 为主，Web Inspector 按需接入。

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

已接入只读 SDK 连接插件（iOS 实例通过）：

```bash
node scripts/smoke-sdk.mjs --url ws://127.0.0.1:47300 --app YOUR_APP_ID
```

证据插件实例验证（真实截图与树、离线回读、ZIP 往返）：

```bash
node scripts/smoke-evidence.mjs --url ws://127.0.0.1:47300 --app YOUR_APP_ID
```
