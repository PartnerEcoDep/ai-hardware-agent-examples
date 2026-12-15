# 构建 Skill 工具链下载更新

日期：2026-12-16。

本轮让开发者可直接提出“下载缺失工具并构建指定板型”或“只准备工具链”，保留四个目标、应用功能、板型参数和产物名称。没有新增烧写或设备日志采集入口。

## 实现内容

- 复用明确指定的兼容工具、已有环境和缓存；缺失的归档依赖按清单下载，SHA-256 校验后使用。新增有限重试、请求超时、失败清理与不输出签名 URL 的下载日志。
- WS63 优先使用兼容本地工具；支持从当前或指定 examples/goldieos 复制完整编译器与链接/签名工具到缓存。缺失时从公开 PartnerEcoDep 示例仓固定 commit 按需获取；可显式使用内部 HTTPS 归档加 SHA-256。
- 示例仓只作为可选工具来源。应用仍从 src/platforms/goldieos/targets 构建，运行依赖仍使用本工程固定归档，不恢复旧示例应用入口。
- 工具准备生成 dependency-result.json，构建成功的 build-result.json 关联该回执。PrepareOnly 的范围是工具链，不表示已编译、烧写或验证设备功能。

## 逐文件修改

以下路径相对于 unified-app；文本行数见同步更新的 repository-guide.md。

| 文件 | 修改 |
|---|---|
| `skills/build-lrd/SKILL.md` | 利尔达下载/构建用法、准备回执、离线与验证范围。 |
| `skills/build-lrd/agents/openai.yaml` | 突出下载缺失工具并构建的调用提示。 |
| `skills/build-szpi/SKILL.md` | 实战派下载/构建用法、准备回执、离线与验证范围。 |
| `skills/build-szpi/agents/openai.yaml` | 实战派开发者调用提示。 |
| `skills/build-hoperun-ws63/SKILL.md` | 润和本地 examples 复用、固定仓库下载、显式来源与交付范围。 |
| `skills/build-hoperun-ws63/agents/openai.yaml` | 润和工具下载和构建提示。 |
| `skills/build-hoperun-simulator/SKILL.md` | 模拟器工具下载、PrepareOnly 和运行库交付说明。 |
| `skills/build-hoperun-simulator/agents/openai.yaml` | 模拟器下载/构建提示。 |
| `skills/_shared/scripts/build.ps1` | 新增 WS63 来源/下载控制参数、工具准备回执与构建关联。 |
| `skills/_shared/scripts/dependencies.ps1` | 下载重试/超时/临时文件校验、缓存复用、来源记录和共用宿主工具获取。 |
| `skills/_shared/scripts/esp-idf.ps1` | 将宿主工具查找移到共用依赖脚本，供 WS63 复用；ESP 构建行为保留。 |
| `skills/_shared/scripts/ws63-tools.ps1` | 新增 WS63 示例工具复用、固定 Git 获取、关键文件校验和缓存规范化。 |
| `skills/_shared/manifests/dependencies.json` | 增加公开 WS63 仓库 commit、工具路径及三个关键文件 SHA-256。 |
| `skills/_shared/references/dependencies.md` | 下载来源、参数、缓存、准备/构建回执和能力边界。 |
| `skills/_shared/references/esp-idf.md` | ESP 安装/EIM 复用与工程组件的离线限制。 |
| `skills/_shared/references/hoperun.md` | 本地工具、公开仓、内部归档和模拟器的完整使用说明。 |
| `skills/_shared/tests/dependencies.tests.ps1` | 扩充至 22 项下载/缓存/离线/参数行为用例。 |
| `skills/_shared/tests/ws63-tools.tests.ps1` | 新增 13 项 WS63 完整资源、校验、缓存与来源用例。 |
| `README.md` | 更新开发者自然语言入口、下载准备及未集成的设备操作范围。 |
| `third_party/goldieos/README.md` | 明确运行归档与编译工具来源分离，补充已确认公开获取途径。 |
| `docs/validation.md` | 记录本轮测试、四目标依赖准备和真实下载结果，保留设备已知问题。 |
| `docs/repository-guide.md` | 增补新增文件说明，更新既有上库范围内逐文件/目录行数及忽略边界。 |
| `docs/changes-build-skills-2026-12-16.md` | 本轮变更与验证摘要。 |

## 验证与限制

- 35 个行为用例分别在 Windows PowerShell 5.1 和 PowerShell 7.7 通过，共 70 次用例执行；四个 Skill 元数据校验与共用 PowerShell 语法检查通过。
- 四目标本机 Offline + PrepareOnly 通过，其中 WS63 从当前 examples 完整复制工具到空缓存。
- Ninja 1.12.1 官方归档真实下载、SHA-256 与执行版本检查通过。
- WS63 固定公开 commit 获取、三个关键 EXE 的 SHA-256、编译器执行与无 Git 离线缓存复用通过。
- 没有重新编译四个应用或操作单板；干净 Windows 全新安装、ESP 工程组件完整离线构建及设备功能不属于本轮验证。ESP 的 Offline 不保证后续组件管理器不联网。
- 当前四个构建 Skill 未封装烧写、设备串口监听/落盘、设备 ID 发现或日志转发。已有底层工具可以独立调用，后续集成需协调串口所有权。

## 胶片

沿用红白灰风格与可编辑手绘流程，更新为 10 页 V1.1，保留 V1.0。增加工具链来源页，修正润和必须手工提供工具包的旧说法，补充开发者简易请求、准备回执、缓存和验证边界。

交付目录为工作区 `deliverables/build-skills-v1/output`。胶片及生成中间文件不属于 unified-app 源码上库清单；下载缓存、测试临时文件和回执同样不上库。
