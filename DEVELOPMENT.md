# 开发工作流

## MihoLens 版本与发布

- `make dist WITH_CORE=1 APP_VERSION=0.1.0-beta.1 BUILD_NUMBER=1` 打包本机架构预览版；省略 `WITH_CORE=1` 生成无核心版。产物位于 `dist/`。
- 主分支 CI 通过后，手动运行 `Release Beta DMG`，输入不带 `v` 的完整版本，例如 `0.1.0-beta.1`。预发布使用独立标签，不覆盖已有版本。
- 正式版需单独确认。先在 `CHANGELOG.md` 中写好对应版本，再运行 `Release DMG`。自动计算忽略预览版，无正式标签时默认从 `0.1.0` 开始。
- 两条发布流程都会在同一提交上重跑 CI，通过后才打包。内置版固定使用 mihomo v1.19.35；升级时同步修改两条工作流。
- 正式版可以推送新标签，或从 main 手动发布。发布前失败可在原提交重试；已有标签须指向本次提交，已有 Release（包括草稿）会中止流程，不覆盖附件。
- `CFBundleShortVersionString` 仅包含三段数字，`MihoLensVersion` 保留完整预览版本。应用检查正式版更新，不推送预览版本。
- `docs/` 使用 pnpm 10.32.1，运行 `pnpm install --frozen-lockfile` 和 `pnpm types:check` 检查文档并同步更新记录。

项目使用 OpenSpec 记录需求、设计和验证任务，使用 CodeGraph 查询 Swift 符号及调用关系。两个工具按固定版本通过 npx 运行，不要求全局安装。

```sh
make spec-check                 # 校验 OpenSpec
make graph                      # 首次索引或同步当前项目
npx --yes @colbymchenry/codegraph@1.6.2 explore saveQuickRule
npx --yes @colbymchenry/codegraph@1.6.2 impact writeConfigData --depth 2
swift test
```

`.codegraph/` 是本地索引，已忽略，不作为源代码提交。CLI 查询前运行 `make graph`，确保图与当前文件一致。MCP 接入可另行配置；本项目的构建不依赖 MCP 或 CodeGraph。

OpenSpec 的变更位于 `openspec/changes/`，项目约束位于 `openspec/config.yaml`。新功能先完善 proposal、design、specs 和 tasks，再实现与验证。当前快捷规则变更为 `quick-add-routing-rule`。

## 分流与流量验证

```sh
MIHOLENS_TEST_PROXY_BENCHMARK=1 swift test -c release --filter proxyRefreshBenchmark
MIHOLENS_TEST_MIHOMO=/absolute/path/to/mihomo swift test --filter isolatedAutomaticSelectionAndChecklist
```

刷新基准使用 16 个选择组与 GLOBAL，按提供商缓存和内联两种模型分别测量。每组预热 5 次，再取 50 次主线程合并数据的 P50 和 P95，不计网络与绘制。真实核心用临时目录、回环控制器、临时代理端口和拒绝规则，不依赖外网。

流量统计首次打开旧库时在事务内迁移聚合表，将策略加入主键，旧记录保留为未知策略。旧版客户端使用不同的写入语句。回退测试请使用独立数据目录或先保留完整的旧库备份。测试使用临时 SQLite 文件。

## 原生配置原则

MihoLens 是 mihomo 管理面板。规则保存到原生 `rules` 或已有 `type: file` 的规则集，同一配置可以脱离 MihoLens 运行。不添加私有规则数据库，也不在启动时做隐式合并。整份订阅覆盖更新的取舍须明确呈现给用户。

## 快捷规则验证

常规测试使用临时目录和注入的校验、应用闭包，覆盖 YAML 编辑、备份恢复、并发修改、来源解析和 provider 格式。

可选的真实核心测试使用独立工作目录、临时本地端口和无代理监听的配置，不操作正在使用的核心：

```sh
MIHOLENS_TEST_MIHOMO=/absolute/path/to/mihomo swift test
```

可选导出编辑器中英文、浅色和深色预览（不会启动核心）：

```sh
MIHOLENS_TEST_RENDER_DIR=/tmp/miholens-preview swift test --filter renderEditorForVisualReview
```

浏览器真实读取需使用打包的 App 手工验证自动化授权，包括允许、拒绝、无标签页及非 HTTP(S) 页面。测试不替用户批准系统权限。

## 代理组图标验证

`swift test --filter ProxyGroupIcon` 覆盖 SVG 的透明度、比例、颜色与本地渐变引用，以及下载校验、请求合并、磁盘缓存和失败后恢复。

可选读取本地目录内的 SVG/PNG，通过正式解码器生成 `rendered/icons.png` 预览，便于核对实际图标。测试不会下载图片或写入运行中 App 的缓存：

```sh
MIHOLENS_TEST_ICON_DIR=/tmp/miholens-icon-fixtures swift test --filter ProxyGroupIcon
```

## 原位规则编辑验证

`NativeRoutingRuleTests` 覆盖按原索引编辑重复项、复杂表达式、自定义注释、流式/锚点/合并 YAML、CRLF 和运行 TUN 设置；`NativeRuleViewModelTests` 验证核心停止时的展示、原生保存、监控基线及外部修改后的冲突恢复。

真实核心测试仍只启动临时目录中的独立进程。`NativeRuleReloadIntegrationTests` 使用 loopback 的 TCP/UDP 回显服务与独立 SOCKS 监听，验证 PID 不变、既有 TCP 连续传输、新连接策略、TUN/端口保持，并记录 UDP 超时数。它通过 `Scripts/probe_native_rule_reload.py` 驱动测试流量；不会发现或修改用户运行中的核心。

```sh
MIHOLENS_TEST_MIHOMO=/absolute/path/to/mihomo swift test
MIHOLENS_TEST_RENDER_DIR=/tmp/miholens-native-preview swift test --filter renderNativeRulesForVisualReview
```

## 分流诊断验证

`RoutingDiagnosticsTests` 验证延迟时间合并和缺失字段、规则统计关联/排序、连接元数据及重复规则候选。渲染使用独立测试配置和 loopback 的无服务目标，避免访问正在使用的控制器。

`RoutingDiagnosticsIntegrationTests` 通过 `Scripts/probe_routing_diagnostics.py` 启动 loopback HTTP 服务与持久 SOCKS 连接，在独立核心上验证真实测量时间、规则命中和连接详情；不写入用户配置或访问正在使用的核心。

```sh
swift test --filter RoutingDiagnosticsTests
MIHOLENS_TEST_MIHOMO=/absolute/path/to/mihomo swift test --filter RoutingDiagnosticsIntegrationTests
MIHOLENS_TEST_RENDER_DIR=/tmp/miholens-diagnostics-preview swift test --filter renderDiagnosticsForVisualReview
```

## 应用分流验证

`ApplicationRoutingTests` 和 `ApplicationRuleViewModelTests` 覆盖应用主可执行文件读取、已观测进程、精确条件校验、原生置顶与去重、进程识别设置、运行态保留、冲突及本地限制。

`ApplicationRoutingIntegrationTests` 复制测试核心到独立临时目录并取消特权位。通过 loopback SOCKS 和回显服务验证 PROCESS-NAME / PROCESS-PATH 匹配、off 到 strict、端口 / TUN 保持、PID 不变及既有 TCP 连续性。测试不访问用户控制器或修改用户配置。

本机 macOS 27 的无特权核心不能获取其他进程的连接信息，独立测试返回 `process not found`。可显式设置 `MIHOLENS_TEST_PROCESS_PRIVILEGES=1`，使用传入的、已具备所需权限的核心可执行文件；仍仅启动临时配置、独立端口和独立进程，不安装、改权限或操作已有核心。不能通过跳过匹配断言来把无进程识别能力视作测试成功。

```sh
swift test --filter 'ApplicationRoutingTests|ApplicationRuleViewModelTests'
MIHOLENS_TEST_MIHOMO=/absolute/path/to/mihomo swift test --filter ApplicationRoutingIntegrationTests
MIHOLENS_TEST_MIHOMO=/absolute/path/to/privileged/mihomo MIHOLENS_TEST_PROCESS_PRIVILEGES=1 swift test --filter ApplicationRoutingIntegrationTests
MIHOLENS_TEST_RENDER_DIR=/tmp/miholens-app-routing-preview swift test --filter renderApplicationRoutingForVisualReview
```

## 代理提供商管理验证

`NativeProxyProviderTests` 覆盖原生 YAML、禁用定义与多个组引用的往返、外部编辑冲突、空组回退和订阅改链。`ProxyProviderViewModelTests` 覆盖停止核心、远程目标、文件冲突及空 API 响应。

`ProxyProviderIntegrationTests` 用临时目录、独立核心和 loopback 订阅、SOCKS、回显服务校验启停、组过滤、改链、空订阅以及预检成功但正式加载失败后的回滚。测试通过 `/connections` 核对两路 TCP 的 `providerChains`，观察重载后两路连接并验证 PID、监听端口和运行设置。不会访问用户控制器或修改用户配置。

```sh
swift test --filter 'NativeProxyProviderTests|ProxyProviderViewModelTests'
MIHOLENS_TEST_MIHOMO=/absolute/path/to/mihomo swift test --filter ProxyProviderIntegrationTests
MIHOLENS_TEST_RENDER_DIR=/tmp/miholens-provider-preview swift test --filter ProxyProviderVisualTests
```

## 原生面板 UI 验证

`swift test --filter 'GeminiRegionTests|BatchAIUnlockTests'` 用中英文拒绝页、Gemini 的 `45631641` / `45617354` 数组与对象标记、登录 / 验证页、YouTube 地区字段及 ChatGPT `/cdn-cgi/trace` 样本验证地区分类。独立 loopback HTTP 代理只接收 CONNECT 并返回 407，核验实际探测使用指定代理、不携带控制器凭据。补充验证同代理首页复核、双项通过、局部复测及手动组成员过滤。检测信号参考 [RegionRestrictionCheck](https://github.com/lmc999/RegionRestrictionCheck/blob/main/check.sh) 和 [UnlockTests](https://github.com/oneclickvirt/UnlockTests/tree/main/transnation)，不能替代真实账号验证。`NativeProxyProviderTests` 另验证表单小时数与原生整数秒往返。

`ProxyPanelToolsTests` 覆盖嵌套组、成员排序与清空 `proxies`、删除依赖、通用订阅默认值与重命名/全参数编辑、重复轮询不计数、当前项保护及站点的控制器响应分类。`ProxyProviderIntegrationTests` 另用独立核心、仅监听 loopback 的 HTTP 失败入口及 SOCKS 转发，验证实际新增或移除子组、删除组、重命名提供商、直连失败后的代理拉取、节点前缀生效和两次失败时的文件快照。检测测试不请求真实站点或用户的订阅链接。

`NativePanelPresentationTests` 覆盖流量曲线的边界与最近 60 个样本、延迟语义阈值、中英文本键和格式参数、短屏幕面板定位，以及节点菜单外部尺寸包含内边距的回归。

`NativePanelVisualTests` 使用临时配置、独立 UserDefaults 和假核心，不启动核心。控制器固定为 `127.0.0.1:1`，状态栏设为纯图标，预览窗口不展示到屏幕；不会发现或控制用户正在使用的核心。预览包括五个页面、空状态、长代理组和节点名称、360pt 短面板、滚动后的置顶筛选区、端口与维护设置，以及六类编辑 / 诊断弹窗和提供商的各项操作。每个场景都导出中文、英文及浅色、深色 PNG。

```sh
swift test --filter NativePanelPresentationTests
MIHOLENS_TEST_RENDER_DIR="$PWD/.build/ui-preview" swift test --filter NativePanelVisualTests
```

可一起导出已有编辑器和业务视图的预览，核对原生来源、订阅覆盖提示及固定底部操作。目录保留在 `.build/`，不提交生成图片：

```sh
MIHOLENS_TEST_RENDER_DIR="$PWD/.build/ui-preview" swift test --filter 'renderNativePanelForVisualReview|renderEditorForVisualReview|renderNativeRulesForVisualReview|renderApplicationRoutingForVisualReview|renderDiagnosticsForVisualReview|ProxyProviderVisualTests'
swift build
swift test
make spec-check
make graph
npx --yes @colbymchenry/codegraph@1.6.2 impact TrafficSparklineGeometry --depth 1
```

视觉验收时检查导航标签、长名称截断方式、延迟与状态颜色、短面板滚动及弹窗底部按钮；用打包 App 补充悬停、键盘、VoiceOver 和减少透明度的系统交互检查。SDK 的减少透明度环境值只读，组件预览通过同一实色背景分支核对外观，不修改系统设置。隐藏预览窗口中的原生开关和默认按钮可能显示为非活动灰色，实际开关状态由位置及文字共同确认。
