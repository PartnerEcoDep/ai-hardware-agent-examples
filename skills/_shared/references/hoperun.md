# Hoperun 独立工程构建

单板入口 `src/platforms/goldieos/targets/ws63`，模拟器入口 `src/platforms/goldieos/targets/windows`。运行依赖来自工程内 `third_party/goldieos/runtime.tar.gz`，由 CMake 校验后解压。工具复用与应用入口分开：可以从旧 examples 取工具，始终构建当前 unified-app，不使用旧 demo presets，也不恢复 `BspRoot`。运行包边界见[运行包说明](../../../third_party/goldieos/README.md)。

## 开发者入口

可以直接提出：“下载并准备润和工具链，暂不编译。” 对应：

```powershell
& "<repo>/skills/_shared/scripts/build.ps1" -Target hoperun-app -RepoRoot "<repo>" -PrepareOnly
```

去掉 `PrepareOnly` 即继续生成 `build/skills/hoperun-app/out/unified_ai_hoperun.fwpkg`。模拟器使用 `-Target hoperun-win`，生成 `build/skills/hoperun-win/unified_ai_simulator.exe`。四个构建入口共用准备引擎，开发者不需要手工逐项下载、解压和拼接命令。

## WS63 工具来源

显式来源任选一种；工具目录结构或校验不符时报告错误。兼容 examples 的工具可复用已经校验的同版本规范化缓存：

| 参数 | 提供内容 |
| --- | --- |
| `GoldieosToolsRoot` | 已整理的工具根，含 `compiler/bin/riscv32-linux-musl-gcc.exe`、`ws63_link_v4.exe`、`ws63_sign_tool.exe` |
| `Ws63ExamplesRoot` | 兼容示例工程的 `examples/goldieos` 根，从其 `tools/build/tools` 复用工具 |
| `Ws63ToolsUrl` + `Ws63ToolsSha256` | 内部 HTTPS 完整工具归档及可信 SHA-256；其他归档参数见依赖参考 |

无显式来源时依次复用已完成校验的规范化缓存、当前工程 `examples/goldieos` 兼容工具、清单本地完整归档或归档缓存；清单配置 HTTPS 归档时使用该来源，仍无来源才从公开仓获取固定版本。需要优先使用指定归档时，显式传入 `Ws63ToolsUrl` 与 `Ws63ToolsSha256`。只复用所需工具，不从旧工程复制构建产物。

公开来源为 [PartnerEcoDep/ai-hardware-agent-examples](https://github.com/PartnerEcoDep/ai-hardware-agent-examples)，固定 commit：

```text
ac580b747ec616614a866a6d1dcd6eb1a70522e4
```

通过 Git 按需获取以下工具，并核对检出 HEAD 和清单中的编译器、链接器、签名器三个 SHA-256：

```text
examples/goldieos/tools/build/tools/
├── compiler/riscv/cc_riscv32_musl_105/cc_riscv32_musl_fp_win/
├── ws63_link_v4.exe
└── ws63_sign_tool.exe
```

复制的是完整 `fp_win` 目录，包含库和 libexec，不只复制 gcc.exe 或 bin。完成后规范化为 `compiler/` 加两个 EXE 的缓存根，后续构建复用。公开仓方式需要 Git，可复用明确路径或现有安装，缺失时通过 winget 准备。Git 网络操作使用有限重试和低速超时；`Offline` 下不会联网获取。

兼容本地 examples 和明确工具根的用法：

```powershell
& "<repo>/skills/_shared/scripts/build.ps1" -Target hoperun-app -RepoRoot "<repo>" -Ws63ExamplesRoot "<旧工程>/examples/goldieos" -PrepareOnly
& "<repo>/skills/_shared/scripts/build.ps1" -Target hoperun-app -RepoRoot "<repo>" -GoldieosToolsRoot "<工具包根>"
```

## 模拟器与交付边界

```powershell
& "<repo>/skills/_shared/scripts/build.ps1" -Target hoperun-win -RepoRoot "<repo>" -MinGWRoot "<mingw64>"
```

未指定 MinGW 时按清单下载校验固定版本，模拟器不需要 WS63 工具。使用电脑网络和默认录放音，不提供 Wi-Fi 配网；构建后检查 PE 导入并复制所需 MinGW 运行库，交付时保留这些 DLL，不自动启动。

共用参数包括 `BuildRoot`、`CacheRoot`、`CMakePath`、`NinjaPath`、`Offline`、`PrepareOnly` 以及下载重试/超时参数。SDK 26.8.0 与 LVGL 源码由工程配套归档提供。WS63 仍使用 Windows 厂商链接/签名工具，采用较短构建路径并保留 Ninja response file。

`PrepareOnly` 写入 `dependency-result.json` 和 `dependencies.log`，记录实际来源、工具路径与适用的校验依据，范围只是工具链。编译成功的 `build-result.json` 关联该回执；准备、编译、从干净 Windows 安装和功能验收分别记录。无凭据可构建；真实对话使用 `LocalConfig` 或 `config/ws63.local.h`，不把真实凭据放入依赖包或上库文件。完整规则见[依赖参考](dependencies.md)。
