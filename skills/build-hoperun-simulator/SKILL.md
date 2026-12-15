---
name: build-hoperun-simulator
description: 在 Windows 下载或复用 MinGW 等工具，准备润和模拟器构建环境并生成 EXE；也用于只准备依赖或排查模拟器编译失败。
---

# Hoperun Windows 模拟器构建

## 定位目标

目标固定为 `hoperun-win`，使用 GoldieOS Windows 后端、MinGW x64 和 Windows SDK 库。从用户指定路径或当前目录定位 unified-app，确认根 `CMakeLists.txt`、`skills/_shared/scripts/build.ps1` 与 `src/platforms/goldieos/targets/windows`。不要把 skill 安装目录当成源码目录。共用资源随工程提供，不要求安装另一个 skill。

读取项目 README、[Hoperun 参考](../_shared/references/hoperun.md) 和[依赖参考](../_shared/references/dependencies.md)，只加载模拟器内容；使用当前平台入口，不套用旧 demo presets。

## 执行

开发者可直接提出：“使用 build-hoperun-simulator，下载缺失工具并生成润和模拟器。” 仅准备环境时加 `PrepareOnly`。

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "<RepoRoot>/skills/_shared/scripts/build.ps1" -Target hoperun-win -RepoRoot "<RepoRoot>"
```

Windows x64、PowerShell 5.1+。优先复用 `MinGWRoot` 或现有工具，缺失时按清单下载校验固定版本 CMake、Ninja 和 MinGW；ConvAI SDK 优先使用工程配套归档，缺失时从清单准备。不需要 WS63 编译器、链接器和签名器。GoldieOS 运行依赖由工程固定归档提供，不使用旧 `BspRoot`。

共用参数：`BuildRoot`、`CacheRoot`、`DependencyManifest`、`PrepareOnly`、`Offline`、`DownloadAttempts`、`DownloadTimeoutSeconds`。归档下载默认最多 3 次、每次超时 120 秒，临时下载通过 SHA-256 校验后才进入有效缓存；详细规则见依赖参考。不自动升级版本或修改系统全局 PATH。

## 交付

默认产物 `build/skills/hoperun-win/unified_ai_simulator.exe`。构建后检查 PE 导入，复制所需 MinGW 运行库；交付时保留这些 DLL，不把 EXE 单独运行当成保证。模拟器使用电脑网络和默认录放音，不提供 Wi-Fi 配网。

准备成功写入 `dependency-result.json` 和 `dependencies.log`；仅准备时状态为 `prepared`、范围为 `toolchain`。构建成功才生成 `build-result.json`，关联准备回执并记录非空产物、大小和 SHA-256。报告产物或准备回执绝对路径，区分工具准备、编译和功能验收，功能状态仍为 `not_run`。默认不启动程序。无凭据仍可编译；真实对话使用 `LocalConfig` 或 `config/ws63.local.h`。不覆盖或提交真实凭据，不公开完整日志，不为构建成功删功能或关闭 TLS 校验。