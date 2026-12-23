<#
  双击启动 DSH 桌面端（Windows 开发态，解包运行）。

  默认走快速路径：直接启动已构建的 Electron 与内置运行时，跳过 prepare:primary-runtime 的下载与复制。
  产物缺失或指定 -Rebuild 时，改为完整准备流程 pnpm --filter @deepseek-ai/dsh-desktop run start。

  日志：apps\desktop\.desktop-dev\logs\
#>
[CmdletBinding()]
param(
  [switch]$Rebuild
)

$ErrorActionPreference = 'Stop'

$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$appRoot = Join-Path $repo 'apps\desktop'
$logDirectory = Join-Path $appRoot '.desktop-dev\logs'
New-Item -ItemType Directory -Force -Path $logDirectory | Out-Null
$logFile = Join-Path $logDirectory 'launch-desktop.log'

function Write-LaunchLog([string]$Message) {
  $stamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
  Add-Content -LiteralPath $logFile -Value "$stamp $Message" -Encoding UTF8
}

function Show-LaunchFailure([string]$Message) {
  Write-LaunchLog "ERROR $Message"
  try {
    Add-Type -AssemblyName System.Windows.Forms
    [void][System.Windows.Forms.MessageBox]::Show("$Message`r`n`r`n日志：$logFile", 'DSH 桌面端启动失败', 'OK', 'Error')
  } catch {
    # 图形消息框不可用时，失败只记录在日志中。
  }
}

function Get-PrimaryRuntimeDirectory {
  $targets = Join-Path $appRoot '.desktop-build\targets'
  if (-not (Test-Path -LiteralPath $targets)) { return $null }
  foreach ($target in Get-ChildItem -LiteralPath $targets -Directory) {
    $candidate = Join-Path $target.FullName 'runtime\primary-runtime'
    if (Test-Path -LiteralPath (Join-Path $candidate 'runtime.json')) { return $candidate }
  }
  return $null
}

function Get-RunningDesktopProcess([string]$UserData) {
  foreach ($process in Get-CimInstance Win32_Process -Filter "Name='electron.exe'" -ErrorAction SilentlyContinue) {
    if ($process.CommandLine -and $process.CommandLine.Contains($UserData)) { return $process }
  }
  return $null
}

function Format-Argument([string]$Value) {
  if ($Value -match '[\s"]') { return '"' + $Value + '"' }
  return $Value
}

function Invoke-FullPrepare {
  Write-LaunchLog 'full prepare: pnpm --filter @deepseek-ai/dsh-desktop run start'
  $pnpm = Get-Command pnpm -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($pnpm) {
    $launcher = $pnpm.Source
    $arguments = @('--filter', '@deepseek-ai/dsh-desktop', 'run', 'start')
  } else {
    $corepack = Get-Command corepack -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $corepack) {
      throw '找不到 pnpm 或 corepack，请先在仓库根目录执行 pnpm run start:desktop。'
    }
    $launcher = $corepack.Source
    $arguments = @('pnpm', '--filter', '@deepseek-ai/dsh-desktop', 'run', 'start')
  }
  $process = Start-Process -FilePath $launcher -ArgumentList $arguments -WorkingDirectory $repo -PassThru -Wait
  if ($process.ExitCode -ne 0) { throw "完整准备流程退出码 $($process.ExitCode)，详见控制台输出和 $logFile。" }
}

try {
  $electron = Join-Path $appRoot 'node_modules\electron\dist\electron.exe'
  $mainBundle = Join-Path $appRoot 'lib\main.js'
  $hostBundle = Join-Path $repo 'apps\desktop-host\lib\index.js'
  $projectRuntime = Join-Path $appRoot '.desktop-build\development\project\desktop-runtime.json'
  $primaryRuntime = Get-PrimaryRuntimeDirectory

  $userData = if ($env:DSH_DESKTOP_USER_DATA_DIR) { $env:DSH_DESKTOP_USER_DATA_DIR } else { Join-Path $appRoot '.desktop-dev\electron-user-data' }
  New-Item -ItemType Directory -Force -Path $userData | Out-Null

  $running = Get-RunningDesktopProcess -UserData $userData
  if ($running) {
    Write-LaunchLog "desktop already running: pid $($running.ProcessId)"
    # 主实例持有单实例锁；第二个实例只做一次聚焦请求，主实例会把隐藏到托盘的窗口重新显示出来。
    $focusArguments = @("--user-data-dir=$userData", $appRoot) | ForEach-Object { Format-Argument $_ }
    Start-Process -FilePath $electron -ArgumentList $focusArguments -WorkingDirectory $appRoot -Wait | Out-Null
    Write-LaunchLog 'focused the running window'
    exit 0
  }

  $missing = @()
  foreach ($path in @($electron, $mainBundle, $hostBundle, $projectRuntime, $primaryRuntime)) {
    if (-not $path -or -not (Test-Path -LiteralPath $path)) { $missing += $path }
  }

  if ($Rebuild -or $missing.Count -gt 0) {
    Write-LaunchLog "fast launch unavailable: $($missing -join '; ')"
    Invoke-FullPrepare
    exit 0
  }

  $dshHome = $env:DSH_HOME
  if (-not $dshHome) {
    $localHome = Join-Path $appRoot '.desktop-dev\home'
    $hasLocalHome = (Test-Path -LiteralPath $localHome) -and @(Get-ChildItem -LiteralPath $localHome -Force -ErrorAction SilentlyContinue).Count -gt 0
    $dshHome = if ($hasLocalHome) { $localHome } else { Join-Path $HOME '.dsh' }
  }

  $mainPort = if ($env:DSH_DESKTOP_MAIN_INSPECT_PORT) { $env:DSH_DESKTOP_MAIN_INSPECT_PORT } else { '9229' }
  $rendererPort = if ($env:DSH_DESKTOP_RENDERER_DEBUG_PORT) { $env:DSH_DESKTOP_RENDERER_DEBUG_PORT } else { '9222' }
  $hostPort = if ($env:DSH_DESKTOP_HOST_INSPECT_PORT) { $env:DSH_DESKTOP_HOST_INSPECT_PORT } else { '9230' }

  Remove-Item Env:ELECTRON_FORCE_IS_PACKAGED -ErrorAction SilentlyContinue
  Remove-Item Env:ELECTRON_RUN_AS_NODE -ErrorAction SilentlyContinue
  $env:DSH_HOME = $dshHome
  $env:DSH_DESKTOP_PRIMARY_RUNTIME_DIR = $primaryRuntime
  $env:DSH_DESKTOP_HOST_INSPECT_PORT = $hostPort
  if (-not $env:DSH_DESKTOP_OPEN_DEVTOOLS) { $env:DSH_DESKTOP_OPEN_DEVTOOLS = '0' }
  if (-not $env:ELECTRON_ENABLE_LOGGING) { $env:ELECTRON_ENABLE_LOGGING = '1' }

  $arguments = @(
    "--inspect=127.0.0.1:$mainPort",
    "--remote-debugging-port=$rendererPort",
    "--user-data-dir=$userData",
    $appRoot
  ) | ForEach-Object { Format-Argument $_ }

  $stdoutLog = Join-Path $logDirectory 'electron-stdout.log'
  $stderrLog = Join-Path $logDirectory 'electron-stderr.log'

  Write-LaunchLog "launch $electron $($arguments -join ' ') (DSH_HOME=$dshHome, runtime=$primaryRuntime)"
  $launched = Start-Process -FilePath $electron -ArgumentList $arguments -WorkingDirectory $appRoot `
    -RedirectStandardOutput $stdoutLog -RedirectStandardError $stderrLog -PassThru
  Write-LaunchLog "electron pid $($launched.Id)"
  exit 0
} catch {
  Show-LaunchFailure $_.Exception.Message
  exit 1
}
