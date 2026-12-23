---
name: build-windows-cua-helper
description: 构建、A/B 验证并部署 Windows CUA helper dsh-cua-windows.exe，同步 desktop/web profile 的 helperPath 并重启开发态桌面。用于截图持续报 WINDOW_CHANGED、NATIVE_STARTUP、改 C# 源码后重建或切换 helperPath 时。不用于 macOS（用 enable-web-computer-use）或模型代码错误。
---

# Windows CUA helper 构建、修复与部署

把 `packages/computer-use/cua-windows` 的 C# 原生 helper 从源码构建、验证、部署到稳定目录，并让 desktop/web 两个 profile 用上它。核心原则：**每一步都要真实证据；没有在真实窗口上看到截图 PNG，就不能宣称修复完成。**

## 0. 先分清是不是本技能的问题

属于本技能：

- `screenshot` 在普通/已最大化窗口上连续重试都返回 `WINDOW_CHANGED`，消息为 *The window size changed during capture*；而 `listApps`/`getState`/UIA 树等通道正常。
- 需要修改 `native/entry/*.cs` 后重建 helper，或切换/回滚 `helperPath`。
- 改完 profile 后需要重启开发态桌面端使其生效。

不属于本技能：

- 模型自己写的自动化代码出错（漏 `await`、臆造 `screenshot()` 方法、用错 API）——那是会话内 Agent 代码问题，不要改 helper。
- `WINDOW_MINIMIZED`：恢复窗口即可，不是缺陷。
- macOS helper/Swift/录屏授权：用同仓库技能 [enable-web-computer-use](../enable-web-computer-use/SKILL.md)。

## 1. 关键事实（先读，避免重复踩坑）

| 事实 | 内容 |
| --- | --- |
| 源码与工程 | `packages/computer-use/cua-windows/native/entry/`，工程 `CuaWindows.csproj`，TFM 为 **net48**；运行时靠系统自带 .NET Framework 4.8，.NET SDK 仅构建期需要（本机已装 SDK 10.0.405，winget id `Microsoft.DotNet.SDK.10`）。 |
| 三种进程模式 | `--serve` 走 `SharedRuntime.Connect`：打开/创建按 runtime 命名的 Job、连接命名管道，连不上时拉起 `--shared-server`，随后作为 lease 连接器泵接 stdio；`--shared-server` 走 `SharedRuntime.Serve`，用命名互斥保证单例，拿不到互斥立即退出；`--bridge` 只是 stdio↔既有管道的透明桥。自验脚本 spawn `--serve` 作引导与 lease 持有者，再直接连管道发 JSON-RPC。单独 spawn `--bridge` 会报乱码 `NATIVE_STARTUP`；直接 spawn `--shared-server` 会报 *The Windows helper lifetime Job is unavailable (Win32 error 2)*。 |
| 单例与管道名 | 管道/互斥/Job 名由 `dsh-cua-<SHA256(用户SID:会话ID)>-<runtimeKey>` 派生（`SharedRuntime.PipeName`）；runtimeKey 必须等于 exe 的 SHA256，`Program.cs` 启动时会用 `Applications.Digest(Environment.ProcessPath)` 独立复算，不符报 `NATIVE_STARTUP`。同一 Windows 会话内同一 exe 只有一个 shared server：对桌面正在使用的同一 exe 跑验证会附着线上 helper，ready 帧的 `pid` 是 `GetNamedPipeServerProcessId` 返回的管道服务器 PID（可能是桌面的子进程），不是新 spawn 的进程。不同 exe 哈希不同、管道名不同，A/B 天然隔离。 |
| runtimeKey | 生产启动参数 `--runtime-key` 必须等于 helper exe 的 SHA256（小写 hex），Host 自动计算；自验脚本同样按 exe 实时计算。 |
| helper 日志 | 写在**被运行的 exe 同目录**下的 `dsh-cua-windows.log`（例如 `%USERPROFILE%\.dsh\cua-helpers\0.3.0-local\win-x64\dsh-cua-windows.log`）。 |
| profile 文件 | desktop：`%USERPROFILE%\.dsh\profiles\desktop\cordis.patch.yml`；web：`%USERPROFILE%\.dsh\profiles\web\cordis.patch.yml`。web 在 Windows 上 CUA 默认激活（`dsh-cua` 的 `enabled` 默认 true 并 provide `cuaEnabled`），只需 `cua-windows` 配置覆盖。 |
| 官方副本 | 本机官方 rc.4 保留在 `%USERPROFILE%\.dsh\cua-helpers\0.3.0-rc.4\win-x64\`，**不要删除**，它是 A/B 对照与回滚路径。 |
| 沙箱 | spawn helper、taskkill、命名管道、写 `%USERPROFILE%\.dsh` 都需要在 TRAE 中关闭沙箱执行（`dangerouslyDisableSandbox: true`）；普通仓库读操作不需要。 |
| PowerShell | 用 `;` 链接命令，不要用 `&&`；复杂逻辑写成文件执行，避免内联 `-e`/`-Command` 转义。 |

## 2. 用日志和 A/B 复现确认错误码

1. 找到当前被加载的 helper 路径：

```powershell
Get-CimInstance Win32_Process -Filter "Name='dsh-cua-windows.exe'" |
  Select-Object ProcessId, ExecutablePath, CommandLine | Format-List
```

2. 看该目录 `dsh-cua-windows.log` 尾部的 `NativeFailure` 错误码与消息，确认是截图尺寸校验而非最小化/超时/权限。
3. 用本技能脚本对**当前 helper** 跑一次只读直连验证（用法见第 4 步），保留失败输出作为基线。不要只凭会话里模型转述的报错下结论。

## 3. 最小补丁（仅在证据支持时）

已知问题与修法（2026-12-19 在本机双屏异缩放环境验证）：

- `native/entry/WindowCapture.cs` 的 `CaptureBitmap` 曾要求第一帧 `frame.ContentSize` 与 `GraphicsCaptureItem.Size` 逐像素相等，否则抛 `WINDOW_CHANGED`。混合 DPI（主屏 125%、副屏 100%）、窗口不可见调整边框（实测 1920×1040 的窗口出帧 1938×1058，宽高各 +18）和早期合成帧都会让二者在窗口未变化时不相等。删除这处过严校验，改为注释说明像素尺寸随响应返回、由 Host 映射到窗口 bounds。
- 上游 commit `fd2effcfe6`（*Remove inappropriate check for screenshot size*，2026-12-14）已删除另一道「截图像素 vs 捕获前 geometry」的检查；rc.4 产物早于该修复且仍含上述第二道残留检查。升级新版 helper 前先确认上游是否已包含同等修复。

**必须保留的安全网，不要一起删：**

- `Capture` 中截图完成后的 geometry 前后复检（宽/高/DPI 变化仍抛 `WINDOW_CHANGED`）。
- `Windows.cs` 的 `RequireObservation`：输入前的几何/DPI 复检，防止坐标点歪。
- 最小化窗口的 `WINDOW_MINIMIZED` 拦截。

补丁遵守仓库规范：最小 diff、不做猜测性重构、不新增 `as unknown`、不改协议字段；**未经用户明确要求不要 git commit**。改完用 `git status -- packages/computer-use/cua-windows` 确认改动半径。

## 4. 构建并部署

运行技能自带脚本（net48 / framework-dependent / Release，发布到临时目录后复制到稳定版本目录，并打印 exe 的 SHA256）：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File `
  .trae/skills/build-windows-cua-helper/scripts/build-deploy.ps1
# 可选参数：
#   -VersionLabel 0.3.0-local     # 部署到 %USERPROFILE%\.dsh\cua-helpers\<label>\win-x64
#   -RepoRoot <path>             # 默认按脚本位置推导仓库根
#   -Dotnet 'C:\Program Files\dotnet\dotnet.exe'
```

注意：

- 已运行的 helper 会锁定其 exe。若覆盖同名 `-VersionLabel` 时复制失败，先按[重启参考](references/desktop-dev-restart.md)停掉桌面端与 helper，或用新的 `-VersionLabel` 部署后改 profile 指向。
- 安装 .NET SDK 前已存在的 shell 中 `dotnet` 可能仍是旧 PATH 快照；用全路径或刷新 `$env:Path`（拼接 Machine+User）。
- 部署后记录 `DEPLOY_OK` 输出的 `helperPath` 与 `sha256`，第 6 步核对进程 `--runtime-key` 时要用。

## 5. 直连协议验证与新旧 A/B

脚本 `scripts/verify-helper.cjs` 自启 `--serve`、读 ready 帧的 named-pipe endpoint、完成 hello，然后依次调用 `listApps → getApp → listWindows → getState → screenshot`，把匹配窗口的 PNG 写入输出目录并打印 `SUMMARY` JSON。全程只读，不点击、不输入。

```powershell
node .trae/skills/build-windows-cua-helper/scripts/verify-helper.cjs `
  <helperExe> <outDir> [maxTargets=4] [nameRegex]
```

A/B 对照（强烈建议，结论最硬）：分别对官方 rc.4 与新构建运行，输出到**不同目录**：

```powershell
$rc4 = "$env:USERPROFILE\.dsh\cua-helpers\0.3.0-rc.4\win-x64\dsh-cua-windows.exe"
$new = "$env:USERPROFILE\.dsh\cua-helpers\0.3.0-local\win-x64\dsh-cua-windows.exe"
node .trae/skills/build-windows-cua-helper/scripts/verify-helper.cjs $rc4 "$env:TEMP\ab-rc4"
node .trae/skills/build-windows-cua-helper/scripts/verify-helper.cjs $new "$env:TEMP\ab-new"
```

验收标准：

- 协议层成功：出现 `HELLO`、`CAPS`（`accessibility:true, screenRecording:true`）与 `SUMMARY`，脚本退出码 0。即使 helper 拒绝所有截图，协议流程仍算跑通（A/B 中 rc.4 预期全失败）。
- 新 helper 的 `SHOT_OK` 中 `pixelWidth/Height` 与窗口 bounds 允许相差不可见边框像素；PNG 文件非空。
- **必须用 Read 工具实际查看至少一张新 PNG**，确认画面真实、不是黑屏/花屏，再向用户报告成功。

进程与清理语义（2026-12-19 实测并核对源码）：脚本末尾 `taskkill /PID <spawnedServePid> /T /F` 只清理它 spawn 的 `--serve` 连接器进程树。若该 exe 的 shared server 已被桌面持有，服务器不在这棵树内，会随桌面的 Job/lease 继续存活（实测验证后 CDP 200、原 helper PID 不变）；若是脚本自己拉起的隔离服务器（例如另一版本的 A/B 对照），Job 随最后一个句柄关闭而终止，整棵树被清干净。不要把输出里的 `SERVE_READY pid` 当成脚本新起的独立进程；跑完用第 7 步的进程列表复核。

## 6. 同步两个 profile 并用 dump-config 校验

两份 `cordis.patch.yml` 都使用同一个 id 定向覆盖块（已验证的精确形式；YAML 中保留 `name`）：

```yaml
- id: cua-windows
  name: '@deepseek-ai/dsh-cua-windows'
  config:
    helperPath: '<USERPROFILE>\.dsh\cua-helpers\0.3.0-local\win-x64\dsh-cua-windows.exe'
```

- `helperPath` 必须写实际绝对路径：把 `<USERPROFILE>` 换成本机用户目录（PowerShell 中为 `$env:USERPROFILE`），YAML 不展开环境变量。

- desktop 文件中该块与 `- id: ui-cua`（含 `blockSystemInput: false`）并存，编辑时不要动 ui-cua 段和其他 MCP 配置。
- web 文件原本可能没有任何 cua 配置，在文件末尾追加上述块即可，**不要**额外添加 ui-cua 段，除非用户要求改 UI 行为。
- 改完在仓库根分别跑组合配置校验，两个进程都必须 exit 0：

```powershell
node --import tsx/esm --input-type=module -e "import {runDumpConfig} from './apps/cli/src/dump-config.ts'; runDumpConfig('web', false, [])"
node --import tsx/esm --input-type=module -e "import {runDumpConfig} from './apps/cli/src/dump-config.ts'; runDumpConfig('desktop', false, [])"
```

desktop 校验时 stderr 出现 `skipping profile bundle "@deepseek-ai/dsh-desktop-host"` 是源码 CLI 环境的既有噪声（桌面由 electron dev 实例提供该 bundle），与本次改动无关。可把输出重定向到临时文件后搜索 `helperPath` 确认合并结果。

## 7. 重启桌面 / 等待 Web 生效并核对进程

- **desktop**：运行中的 Electron 在宿主启动时读取一次配置，必须完全重启。精确的开发态重启配方、必需环境变量和已知坑（`ELECTRON_FORCE_IS_PACKAGED`、`DSH_DESKTOP_PRIMARY_RUNTIME_DIR`、不要用 CDP `/json/close` 关 DevTools 等）见 [references/desktop-dev-restart.md](references/desktop-dev-restart.md)。
- **web**：无需动桌面；下次 `pnpm dsh --profile web` 或 `pnpm run dev:web` 启动时读取新配置。

重启后用进程证据确认加载的是新 helper：

```powershell
Get-CimInstance Win32_Process -Filter "Name='dsh-cua-windows.exe'" |
  ForEach-Object { "$($_.ProcessId) $($_.ExecutablePath)`n  $($_.CommandLine)" }
```

预期：`ExecutablePath` 指向新目录；`--runtime-key` 等于第 4 步的 sha256；`--host-pid` 指向运行 `dsh-desktop-host\lib\index.js` 的那个 electron 宿主进程（不是 electron 主进程）。随后在桌面会话里做一次真实截图/CUA 调用收尾。

## 8. 收尾与汇报

- 删除仓库根的一次性 smoke/验证脚本（验证逻辑应沉淀在本技能 `scripts/` 或系统 Temp 中），用 `git status` 确认工作区只剩预期的源码改动与新增技能文件。
- 临时 A/B 输出目录与重启脚本放在 `$env:TEMP`，可保留最近一次截图作为证据，但不要写进仓库。
- 向用户如实说明：本机 helper 为源码构建、**未签名**；官方 rc.4 副本保留；仓库有未提交的 C# 改动；桌面需重启、web 下次启动生效。
- 不主动 commit；用户要求提交时再按仓库 git 规范处理。

## 回滚

把两份 profile 的 `helperPath` 改回 `%USERPROFILE%\.dsh\cua-helpers\0.3.0-rc.4\win-x64\dsh-cua-windows.exe`（或删除整个 `cua-windows` 覆盖块以恢复默认下载解析），然后按[重启参考](references/desktop-dev-restart.md)重启桌面。删除 `0.3.0-local*` 部署目录不影响官方副本。

## 参考

- 桌面开发态重启完整配方：[references/desktop-dev-restart.md](references/desktop-dev-restart.md)
- macOS / Web 启用 CUA（Swift helper、TCC 授权）：[../enable-web-computer-use/SKILL.md](../enable-web-computer-use/SKILL.md)
- 生产 spawn 契约：`packages/computer-use/cua-windows/src/native-runtime.ts`
- 捕获与几何校验源码：`packages/computer-use/cua-windows/native/entry/WindowCapture.cs`、`Windows.cs`
- 上游相关提交：`fd2effcfe6`（Remove inappropriate check for screenshot size）
