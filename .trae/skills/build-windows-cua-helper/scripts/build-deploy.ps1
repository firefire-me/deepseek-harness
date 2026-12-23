<#
.SYNOPSIS
  Builds the Windows DSH CUA native helper (net48, framework-dependent) from
  packages/computer-use/cua-windows and deploys the publish output to a stable
  versioned directory under %USERPROFILE%\.dsh\cua-helpers.

.DESCRIPTION
  The deployed dsh-cua-windows.exe is an unsigned local source build. Keep the
  official downloaded copies under cua-helpers\0.3.0-rc.* intact for rollback.
  A running helper locks its exe; either stop the desktop app first or deploy
  under a new -VersionLabel and point the profiles at the new path.

.PARAMETER VersionLabel
  Destination folder name under %USERPROFILE%\.dsh\cua-helpers. Default 0.3.0-local.

.PARAMETER RepoRoot
  Repository root. Defaults to four levels above this script
  (.trae/skills/<skill>/scripts -> repo root).

.PARAMETER Dotnet
  Path to dotnet.exe. Defaults to C:\Program Files\dotnet\dotnet.exe when present,
  otherwise the dotnet resolved from PATH.

.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File .trae/skills/build-windows-cua-helper/scripts/build-deploy.ps1
#>
[CmdletBinding()]
param(
  [string]$VersionLabel = '0.3.0-local',
  [string]$RepoRoot,
  [string]$Dotnet
)

$ErrorActionPreference = 'Stop'

if (-not $RepoRoot) {
  $RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..\..')).Path
}
$project = Join-Path $RepoRoot 'packages\computer-use\cua-windows\native\entry\CuaWindows.csproj'
if (-not (Test-Path $project)) {
  throw "CuaWindows.csproj not found at: $project"
}

if (-not $Dotnet) {
  $systemDotnet = 'C:\Program Files\dotnet\dotnet.exe'
  if (Test-Path $systemDotnet) { $Dotnet = $systemDotnet } else { $Dotnet = 'dotnet' }
}

# Reject labels that escape the helpers root or contain path separators.
if ($VersionLabel -notmatch '^[A-Za-z0-9._-]+$') {
  throw "Invalid -VersionLabel '$VersionLabel'; allowed: letters, digits, dot, underscore, hyphen"
}

$stage = Join-Path $env:TEMP ('dsh-cua-build-' + [guid]::NewGuid().ToString('N'))
$dest = Join-Path $env:USERPROFILE (".dsh\cua-helpers\$VersionLabel\win-x64")

try {
  Write-Output "BUILD project: $project"
  Write-Output "DOTNET: $Dotnet"
  & $Dotnet publish $project `
    --configuration Release `
    --self-contained false `
    --output $stage `
    -p:EnableWindowsTargeting=true
  if ($LASTEXITCODE -ne 0) {
    throw "dotnet publish failed with exit code $LASTEXITCODE"
  }

  $builtExe = Join-Path $stage 'dsh-cua-windows.exe'
  if (-not (Test-Path $builtExe)) {
    throw "publish succeeded but $builtExe is missing"
  }

  New-Item -ItemType Directory -Force -Path $dest | Out-Null
  Copy-Item -Path (Join-Path $stage '*') -Destination $dest -Recurse -Force

  $destExe = Join-Path $dest 'dsh-cua-windows.exe'
  if (-not (Test-Path $destExe)) {
    throw "deploy copy finished but $destExe is missing"
  }
  $hash = (Get-FileHash $destExe -Algorithm SHA256).Hash.ToLower()
  $fileCount = (Get-ChildItem $dest -File -Recurse | Measure-Object).Count

  Write-Output 'DEPLOY_OK'
  Write-Output "helperPath: $destExe"
  Write-Output "sha256: $hash"
  Write-Output "files: $fileCount"
}
finally {
  if (Test-Path $stage) {
    Remove-Item $stage -Recurse -Force -ErrorAction SilentlyContinue
  }
}
