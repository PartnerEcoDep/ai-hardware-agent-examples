# 依赖下载、缓存与验证边界

默认清单 `skills/_shared/manifests/dependencies.json` 上库；`manifests/cache/`、`manifests/local.json` 和直接放在 manifests 的二进制包不上库。不要把解压工具链散放到目录根，使用缓存子目录。开发者可直接让 Codex 使用对应构建 skill，也可调用 `build.ps1`；目录存在不等于客户端已完成 skill 安装。

## 固定来源与复用

| 依赖 | 缺失时的准备方式 | 校验依据 |
| --- | --- | --- |
| CMake 4.0.3 | 官方 Windows ZIP | 官方 SHA-256 文件 |
| Ninja 1.12.1 | 官方 ninja-win.zip | 下载官方资产后固定在清单的 SHA-256 |
| MinGW / WinLibs 13.2.0 | 官方 Windows ZIP | 官方校验文件 |
| ConvAI SDK 26.8.0 | 优先工程配套包，再使用固定下载地址 | 项目记录的发布包 SHA-256 |
| ESP-IDF 6.1 | 固定版本及子模块，执行对应 install.bat | 固定版本；其工具安装由 IDF 管理 |
| WS63 编译、链接和签名工具 | 规范化缓存、兼容 examples 工具、本地归档或公开仓固定 commit | 归档 SHA-256，或固定 commit 加 3 个关键文件 SHA-256 |

工具明确路径与已有环境优先。Python/Git 缺失时可通过 winget 用户级安装；没有 winget 时明确提供工具路径或先准备 App Installer。不自动升级已固定依赖。WS63 的完整来源顺序、公开仓路径和示例见 [Hoperun 参考](hoperun.md)；ESP 已有 EIM 环境见 [ESP-IDF 参考](esp-idf.md)。

## 内部归档与显式目录

润和单板可直接指定已知 HTTPS 工具归档，无需修改公共清单：

```powershell
& "<repo>/skills/_shared/scripts/build.ps1" -Target hoperun-app -RepoRoot "<repo>" -PrepareOnly `
    -Ws63ToolsUrl "https://<内部制品库>/<固定包名>.zip" `
    -Ws63ToolsSha256 "<发布方提供的64位SHA-256>"
```

`Ws63ToolsUrl` 和 `Ws63ToolsSha256` 必须成对，URL 须为绝对 HTTPS 地址；仅限 `hoperun-app`，与 `GoldieosToolsRoot`、`Ws63ExamplesRoot` 互斥。`Ws63ToolsRelativeRoot` 默认 `.`，用于指定归档内工具根；无文件后缀的下载地址用 `Ws63ToolsArchiveName` 指定如 `ws63-tools.zip`。签名 URL 和真实凭据不要放入上库文件。

需要长期覆盖时，将 dependencies.json 复制为忽略的 local.json，保留其他项，仅修改 `ws63_tools`，再以 `DependencyManifest` 传入：

```json
"ws63_tools": {
  "version": "<内部发布版本>",
  "local_path": "goldieos-ws63-tools.tar.gz",
  "url": "https://<内部制品库>/<固定包名>.zip",
  "sha256": "<发布方提供的64位SHA-256>",
  "relative_root": "."
}
```

`local_path` 相对清单目录；存在则校验本地包，不存在可继续查缓存或配置的下载来源。ZIP/TAR 按内容哈希解压缓存，`relative_root` 指工具根。WS63 包只需要完整 `compiler/`、链接器和签名器，不需要旧示例应用。显式 `GoldieosToolsRoot`、`MinGWRoot`、`SdkRoot` 为用户管理的解压目录，仅执行所需结构检查，不能声称整个目录已经过归档哈希校验。

## 下载失败、日志与离线边界

- `DownloadAttempts` 默认 3，允许 1–5；`DownloadTimeoutSeconds` 默认 120，允许 1–3600 秒。归档按请求设置超时，下载到临时文件，SHA-256 通过后才成为有效缓存。
- HTTP 4xx 中除 408、429 外不重复尝试；中断和可重试错误在次数范围内重试。校验失败停止，不用未验证文件继续构建。
- WS63 的 Git 网络步骤同样有有限重试，并配置 HTTP 低速阈值与超时。低速超时不是整个 Git 操作的墙钟时限；ESP-IDF 的克隆/安装、winget 与归档下载也不能统称为一个超时保证。
- 准备过程写 `dependencies.log`，下载错误使用脱敏摘要，不输出签名 URL。构建日志仍可能包含本地配置，公开前需检查，不贴完整私有日志。
- `Offline` 禁止准备阶段下载、联网引导和 IDF 安装。ESP 后续 reconfigure 的组件管理器仍可能获取 managed_components；完整离线构建还需事先备齐并验证工程组件，不能仅靠此开关承诺。

## 准备回执与构建回执

`PrepareOnly` 在准备后停止，不生成新镜像。准备成功会写入构建目录的 `dependency-result.json`：`status=prepared`、`scope=toolchain`，列出实际工具路径、依赖来源、适用的归档哈希和 Git revision，以及清单哈希和日志位置。显式工具目录或 PATH 复用没有归档哈希时如实记录，不伪造校验证明。

准备回执的 `project_components=not_checked` 表示未预取或验收 ESP 工程组件，不能视为完整离线工程就绪。随后编译成功才生成 `build-result.json`：记录非空产物、大小和 SHA-256，并通过 `dependency_report` 关联准备回执。两类回执的 `functional_validation` 均为 `not_run`；默认不烧写、不启动。

当前入口未封装烧写、模拟器启动或设备串口日志采集。`dependencies.log`、`configure.log`、`build.log` 等属于工具准备/构建过程；持续记录单板业务日志、发现设备 ID 和转发给外部查看器是后续能力，不能与构建日志混为一谈。

脚本解析、失败路径、缓存校验、本机独立目录构建、下载引导、干净 Windows 全链路和功能验收应分别记录。借用已有工具构建不等于干净 Windows 安装通过；新机器验收应从源码与已说明依赖来源开始，不复制已有 build 产物充当构建成功。
