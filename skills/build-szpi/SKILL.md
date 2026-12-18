---
name: build-szpi
description: 在 Windows 下载或复用工具链，准备立创实战派 ESP32-S3构建环境并生成镜像；也用于只准备依赖或排查该目标的编译失败。
---

# 立创实战派 ESP32-S3 构建

## 定位目标

目标固定为 `szpi`，使用 ESP-IDF 6.1，板级参数为 16 MB Flash / Octal PSRAM。从用户指定路径或当前目录定位 unified-app，确认根 `CMakeLists.txt`、`skills/_shared/scripts/build.ps1` 与 `src/platforms/esp_idf`。不要把 skill 安装目录当成源码目录。共用资源随工程提供，不要求安装另一个 skill。

读取项目 README、[ESP-IDF 参考](../_shared/references/esp-idf.md) 和[依赖参考](../_shared/references/dependencies.md)，只加载本目标内容。

## 执行

开发者可直接提出：“使用 build-szpi，下载缺失工具链并构建立创实战派镜像。” 若只准备环境，加 `PrepareOnly`。

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "<RepoRoot>/skills/_shared/scripts/build.ps1" -Target szpi -RepoRoot "<RepoRoot>"
```

Windows x64、PowerShell 5.1+。优先复用明确路径或现有工具，缺失时按清单准备固定版本 CMake、Ninja、ESP-IDF 及其工具。缺 Python/Git 时可通过 winget 准备；已有 EIM 使用 `IdfToolsRoot` 和对应虚拟环境 `PythonPath`。不自动升级版本，不修改系统全局 PATH。

Windows 长路径：脚本会自动为过长的 ESP-IDF 工具根建立并复用短目录联接，无需映射虚拟盘或重复下载。若系统不能创建联接，可在当前终端设置 `IDF_TOOLS_PATH` 为可写短目录（如 `D:/idf-tools`）。建议源码和 `BuildRoot` 也使用较短路径；切换工具路径时使用新的构建目录，保留旧镜像和回执。已有工具链可按 ESP-IDF 参考配置本机自动复用。

共用参数：`BuildRoot`、`CacheRoot`、`DependencyManifest`、`PrepareOnly`、`Offline`、`DownloadAttempts`、`DownloadTimeoutSeconds`。归档下载默认最多 3 次、每次超时 120 秒；详细校验、Git 超时及缓存规则见依赖参考。`PrepareOnly` 仅准备工具链，不预取 ESP managed_components；`Offline` 禁止准备阶段下载和 IDF 安装，后续 ESP reconfigure 的组件管理器仍可能联网。

## 交付

默认产物 `build/skills/szpi/unified_ai_szpi_merged.bin`，烧写地址 `0x0`，不可跨板使用。每个目标独立构建目录、共用依赖缓存。准备成功写入 `dependency-result.json` 和 `dependencies.log`；构建成功才生成 `build-result.json`，关联准备回执并记录非空产物、大小和 SHA-256。仅准备时状态为 `prepared`、范围为 `toolchain`。

报告产物或准备回执的绝对路径与验证范围，区分下载验证、已有环境构建、干净 Windows 安装和功能验收；功能状态仍为 `not_run`。默认不烧写、不启动。`config/local.defaults` 仅首次生成配置时生效，不覆盖现有凭据；无凭据仍可编译，真实对话需私有配置。不要公开完整日志或密钥，不为构建成功删功能或关闭 TLS 校验。
