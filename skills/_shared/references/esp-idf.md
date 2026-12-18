# ESP-IDF：利尔达与实战派

目标 `lrd` 和 `szpi` 共享根 CMake 分发入口与 `src/platforms/esp_idf` 平台构建，板型分别为 `UNIFIED_BOARD=lrd/szpi`。每个目标使用独立构建目录，避免 sdkconfig、分区和产物互相覆盖。开发者只需选择板型，让对应 skill 准备工具并构建，不必手工组合 IDF 环境命令。

## 下载准备与已有环境复用

```powershell
& "<repo>/skills/_shared/scripts/build.ps1" -Target lrd -RepoRoot "<repo>" -PrepareOnly
& "<repo>/skills/_shared/scripts/build.ps1" -Target szpi -RepoRoot "<repo>" -IdfRoot "<esp-idf>"
```

缺少 `IdfRoot` 时获取清单固定的 ESP-IDF v6.1 及子模块，由该版本 `install.bat esp32s3` 准备匹配工具，随后 `export.bat` 注入当前进程环境。CMake、Ninja 按清单准备固定版本，Python/Git 可复用显式路径或现有安装，缺失时使用 winget 用户级安装。没有 winget 的机器先准备 App Installer，或提供 `PythonPath`、`GitPath`。不自动升级版本，不修改系统全局 PATH，不绕过安装失败。

官方安装说明见 [ESP-IDF 6.1 Windows setup](https://docs.espressif.com/projects/esp-idf/en/v6.1/esp32s3/get-started/windows-setup.html)。普通安装可沿用 `IDF_TOOLS_PATH`，新安装默认放入 `CacheRoot/idf-tools`。

已有 EIM 环境可明确传入工具根与虚拟环境解释器：

```powershell
& "<repo>/skills/_shared/scripts/build.ps1" -Target lrd -RepoRoot "<repo>" `
    -IdfRoot "<esp-idf>" -IdfToolsRoot "<直接包含 xtensa-esp-elf、cmake、ninja 的工具根>" `
    -PythonPath "<EIM虚拟环境>/Scripts/python.exe"
```

该模式从当前 IDF 的 `tools/tools.json` 导出推荐版本的已安装工具路径，不调用传统 export.bat，也不安装缺失工具。普通从零安装仍走 install.bat/export.bat。不要用不属于该虚拟环境的系统 Python 冒充 EIM 已准备环境。

## Windows 长路径与本机工具复用

工具根路径超过 40 个字符时，脚本优先在用户本地应用数据目录下创建并复用短目录联接（`ai-<路径摘要>`），必要时尝试缓存所在磁盘根目录；会检查联接确实指向预期工具目录，不覆盖已有目录。工具下载、解压、Python 环境和编译使用短路径，无需 `subst` 虚拟盘。目录联接不会复制工具文件，构建完成后保留供后续复用。如果无法建立联接，可提前设置当前终端的 `$env:IDF_TOOLS_PATH = 'D:/idf-tools'`，指向可写短目录。源码与构建目录也宜放在短路径（例如通过 `BuildRoot` 指定），避免工具根之外的 Windows 路径限制。

如需让已准备好的本机环境在后续构建中自动复用，可以在默认忽略的 `CacheRoot/esp-idf-local.json` 中保存以下绝对路径，团队采用自定义 CacheRoot 时也应保留该文件在版本控制之外：

```json
{
  "idf_root": "D:/local/esp-idf",
  "tools_root": "D:/idf-tools",
  "python_path": "D:/idf-tools/python_env/idf6.1_py3.12_env/Scripts/python.exe"
}
```

上述路径仅为示例。支持 EIM 的平铺工具目录和普通 ESP-IDF 安装的 `tools/` 子目录。显式的 `IdfToolsRoot` 或 `PythonPath` 优先于本机配置。若旧构建缓存引用了不同盘符或工具位置，请使用新 `BuildRoot` 或先归档旧构建目录，再重新配置；无需清理工具下载缓存。若旧的 X 盘由 `subst` 创建，确认新构建不再引用后可执行 `subst X: /D` 取消映射。不要删除实际工具目录或正在使用的联接。

## 仅准备与离线边界

`PrepareOnly` 在工具链准备后写 `dependency-result.json` 和 `dependencies.log`，状态 `prepared`、范围 `toolchain`；不生成新镜像，不预取 ESP managed_components。SDK 26.8.0 头文件和 esp32s3 静态库成套使用；LVGL、esp_codec_dev、cJSON 仍由项目 manifest 和 dependencies.lock 决定，不替换任意新版。

`Offline` 禁止准备阶段下载和 IDF 安装，要求完整 IDF（含子模块）、Python 环境及匹配工具缓存已就绪，仅有 IDF ZIP 不够。后续 ESP reconfigure 的组件管理器仍可能联网获取工程依赖；完全离线构建还需提前备齐并验证这些组件，不能将工具链准备回执视为整个工程离线就绪。

归档下载默认最多 3 次，每次超时 120 秒，通过 SHA-256 校验后才缓存。Git 网络步骤使用有限重试和低速超时，不等同于整个安装过程的总耗时限制。详见[依赖参考](dependencies.md)。网络失败保留脱敏下载诊断；不关闭 TLS，也不切换到来源不明的镜像。

## 产物与私有配置

利尔达为 8 MB Flash / Quad PSRAM，实战派为 16 MB Flash / Octal PSRAM。esptool 从实际 flash_args 合并引导、分区表、OTA 初始数据和应用，生成 `unified_ai_lrd_merged.bin` / `unified_ai_szpi_merged.bin`（地址 `0x0`），不可跨板使用。

编译成功生成的 `build-result.json` 记录产物大小与 SHA-256，并关联准备回执；`functional_validation=not_run`，不代表烧写或功能成功。默认不烧写、不启动。`config/local.defaults` 仅首次生成配置时生效，不覆盖已有凭据；无该文件仍可编译，真实对话需用户私有配置。构建日志可能包含 Kconfig 值，不公开完整日志或提交真实凭据。
