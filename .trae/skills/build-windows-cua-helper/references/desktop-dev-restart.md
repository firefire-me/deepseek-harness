# 重启开发态桌面端以加载新的 helperPath

`cordis.patch.yml` 中的 `cua-windows.config.helperPath` 只在 desktop host 启动时读取一次。修改 profile 或重新部署同名 helper 后，需要完全重启 Electron 开发实例。以下配方在 2026-12-19 的 Windows + PowerShell 7 + Electron 44 环境实测可用。

## 1. 先确认现状（不要误杀无关 Electron 应用）

```powershell
Get-CimInstance Win32_Process -Filter "Name='electron.exe'" |
  Select-Object ProcessId, ParentProcessId, CommandLine | Format-List
```

识别三个角色：

- **electron 主进程**：命令行是 `electron.exe --inspect=127.0.0.1:9229 --remote-debugging-port=9222 --user-data-dir=...apps\desktop\.desktop-dev\electron-user-data ...apps\desktop`，没有 `--type=`。
- **desktop-host 宿主**：也是 `electron.exe`，但命令行含 `--expose-internals --inspect=127.0.0.1:9230 ...\.desktop-build\development\project\node_modules\@deepseek-ai\dsh-desktop-host\lib\index.js ...`。CUA helper 的 `--host-pid` 指向它。
- **CUA helper**：`dsh-cua-windows.exe --serve ... --host-pid <host pid>` 加一个 `--shared-server` 子进程。

CDP 入口：`http://127.0.0.1:9222/json/list`，正常页面 target 的 URL 为 `dsh-app://app/`。

## 2. 停止旧实例

```powershell
# 用第 1 步看到的主进程 PID；/T 连带 renderer/gpu/host 子进程树
taskkill /PID <mainElectronPid> /T /F

# 若 host 或 helper 残留，按路径过滤后再杀（避免动其他 Electron 应用）
Get-CimInstance Win32_Process -Filter "Name='dsh-cua-windows.exe'" |
  Where-Object { $_.ExecutablePath -like '*\.dsh\cua-helpers\*' } |
  ForEach-Object { taskkill /PID $_.ProcessId /T /F }
```

杀完确认 `Get-Process electron,dsh-cua-windows -ErrorAction SilentlyContinue` 中属于本仓库的进程已清空。会话内容已持久化，重启后自动恢复；但当前停在 `ask_user_question` 的卡片 UI 会被打断，用户可在会话历史中继续。

## 3. 直接 Start-Process 重启（等价 scripts/dev.ts 的 launchElectron）

**必须在同一条 PowerShell 命令/脚本里完成环境变量清理与启动**，因为 TRAE 注入的 shell 带 `ELECTRON_FORCE_IS_PACKAGED=true`，会让 `apps/desktop/lib/main.js` 走打包分支；而仅清这个变量还不够——unpackaged 启动强制要求 `DSH_DESKTOP_PRIMARY_RUNTIME_DIR`，缺失时进程立即退出并打印：

```text
Error: dsh desktop: DSH_DESKTOP_PRIMARY_RUNTIME_DIR is required for an unpackaged launch
```

可用配方（路径中的 electron pnpm 哈希目录在 `pnpm install` 后可能变化；先用
`Get-ChildItem .\node_modules\.pnpm -Directory -Filter 'electron@*'`
确认实际目录）：

```powershell
Remove-Item Env:ELECTRON_FORCE_IS_PACKAGED -ErrorAction SilentlyContinue

# 以下命令在仓库根执行，$repo 即当前仓库路径
$repo = (Get-Location).Path

$env:DSH_HOME = "$env:USERPROFILE\.dsh"
$env:DSH_DESKTOP_PRIMARY_RUNTIME_DIR = "$repo\apps\desktop\.desktop-build\targets\win-x64\runtime\primary-runtime"
$env:DSH_DESKTOP_HOST_INSPECT_PORT = '9230'
$env:DSH_DESKTOP_OPEN_DEVTOOLS = '0'   # 关键：不要用 1，原因见第 5 节
$env:ELECTRON_ENABLE_LOGGING = '1'

$exe = "$repo\node_modules\.pnpm\electron@44.11.5_supports-color@9.4.0\node_modules\electron\dist\electron.exe"
$app = "$repo\apps\desktop"
$udd = Join-Path $app '.desktop-dev\electron-user-data'
$ts  = Get-Date -Format 'yyyyMMdd-HHmmss'

$p = Start-Process -FilePath $exe `
  -ArgumentList @(
    '--inspect=127.0.0.1:9229',
    '--remote-debugging-port=9222',
    "--user-data-dir=$udd",
    $app
  ) `
  -WorkingDirectory $app `
  -RedirectStandardOutput (Join-Path $udd "logs\launch-$ts-stdout.log") `
  -RedirectStandardError  (Join-Path $udd "logs\launch-$ts-stderr.log") `
  -PassThru

"NEW_ELECTRON_PID=$($p.Id)"
```

`Start-Process` 拉起的进程独立于执行命令的 shell，命令结束后继续存活。执行需要关闭 TRAE 沙箱。

### 首选的正规入口（当构建产物是最新时）

```powershell
pnpm --filter @deepseek-ai/dsh-desktop run start
# 等价于 tsx scripts/dev.ts --skip-build：
# 自动 prepareDevelopmentProject/preparePrimaryRuntime，并注入上述全部环境变量
```

它依赖 `npm_execpath`/pnpm 上下文，必须通过 pnpm 运行；需要重新构建前端/native 产物时用 `pnpm run dev:desktop`（不带 `--skip-build`）。直接 `Start-Process` 配方用于复现当前正在运行的命令行、跳过重新构建。

## 4. 等待并验证

约 4–30 秒后 CDP 出现页面 target：

```powershell
for ($i=0; $i -lt 30; $i++) {
  Start-Sleep -Seconds 4
  try {
    $page = Invoke-RestMethod 'http://127.0.0.1:9222/json/list' -TimeoutSec 3 |
      Where-Object { $_.url -like 'dsh-app://*' } | Select-Object -First 1
    if ($page) { "PAGE_UP: $($page.title)"; break }
  } catch {}
}
```

再确认 helper 已由宿主自动拉起且路径/哈希正确：

```powershell
Get-CimInstance Win32_Process -Filter "Name='dsh-cua-windows.exe'" |
  ForEach-Object { "PID=$($_.ProcessId)`nPATH=$($_.ExecutablePath)`nCMD=$($_.CommandLine)`n" }
```

预期：

- `ExecutablePath` 指向 profile 中配置的目录（如 `0.3.0-local\win-x64\dsh-cua-windows.exe`）。
- `--runtime-key` 等于该 exe 的 SHA256（`Get-FileHash <exe> -Algorithm SHA256` 的小写值）。
- `--host-pid` 等于第 1 步识别的 desktop-host 宿主 PID。
- helper 同目录日志末尾是干净的 `Startup` / `Shared server PID ...`，无 `NativeFailure`。

最后在桌面会话中做一次真实 CUA 截图调用，并可用
[`scripts/verify-helper.cjs`](../scripts/verify-helper.cjs) 的只读直连结果作旁证。

## 5. 已知坑

- **不要通过 CDP HTTP `GET /json/close/<id>` 关闭自动打开的 DevTools target。** 2026-12-19 实测：对两个 `devtools://` target 调用后均返回 `Target is closing`，随后整个 Electron 应用退出（CDP 拒连、所有 electron/helper 进程消失），stderr 没有崩溃栈。需要 DevTools 时把 `DSH_DESKTOP_OPEN_DEVTOOLS` 设为 `1` 让它随应用正常开关；自动化重启时固定用 `0`。
- 首次直启若忘记 `DSH_DESKTOP_PRIMARY_RUNTIME_DIR`，进程会立刻退出且 CDP 只短暂可用；旧日志保留在 `logs\launch-<时间戳>-stderr.log`，新启动请使用新时间戳文件，不要覆盖旧证据。
- 源码 CLI 跑 `runDumpConfig('desktop')` 会有 `skipping profile bundle "@deepseek-ai/dsh-desktop-host"` 警告，这是正常噪声；该 bundle 由 electron dev 实例从 `.desktop-build\development\project` 提供。
- Web profile 不随桌面重启生效或失效：web 在下次 `pnpm dsh --profile web` / `pnpm run dev:web` 启动时读取同一份 patch。
