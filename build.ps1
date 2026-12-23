#!/usr/bin/env pwsh
# Builds SillyCompress from Blood source on Windows.
#
#   .\build.ps1                 # release build
#   .\build.ps1 -Dev            # debug/dev build
#   .\build.ps1 -Out path.exe   # custom binary output path
#
# Builds SillyCompress.exe, then stages dist\ with the executable and
# ffmpeg.exe/ffprobe.exe when they are available on PATH.
[CmdletBinding()]
param(
    [switch]$Dev,
    [Alias("o")]
    [string]$Out = "",
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$BloodArgs = @()
)

$ErrorActionPreference = "Stop"
$Root = $PSScriptRoot
if (-not $Root) {
    $Root = Split-Path -Parent $MyInvocation.MyCommand.Path
}

$Entry = "silly.app.main"
$OutPath = if ($Out) {
    if ([System.IO.Path]::IsPathRooted($Out)) { $Out } else { Join-Path $Root $Out }
} else {
    Join-Path $Root "SillyCompress.exe"
}

$OutDir = Split-Path -Parent $OutPath
if ($OutDir -and -not (Test-Path -LiteralPath $OutDir)) {
    New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
}

$mode = if ($Dev) { "--dev" } else { "--release" }
if (-not $Dev) {
    if (-not $env:BLOOD_LTO) { $env:BLOOD_LTO = "full" }
    $pgo = Join-Path $Root ".pgo\silly.profdata"
    if (-not $env:BLOOD_PGO_USE -and -not $env:BLOOD_PGO_GENERATE -and (Test-Path -LiteralPath $pgo)) {
        $env:BLOOD_PGO_USE = $pgo
    }
    $pgoLabel = if ($env:BLOOD_PGO_USE) { "use $($env:BLOOD_PGO_USE)" } else { "off" }
    Write-Host "==> Optimizations: release -O3, LTO=$($env:BLOOD_LTO), PGO=$pgoLabel, CPU=$(if ($env:BLOOD_CPU) { $env:BLOOD_CPU } else { 'target baseline' })"
}
$buildArgs = @("build", $Entry, "-o", $OutPath, $mode) + $BloodArgs

Write-Host "==> Building $Entry ($mode)"
Push-Location $Root
try {
    & blood @buildArgs
    $code = $LASTEXITCODE
} finally {
    Pop-Location
}
if ($code -ne 0) {
    Write-Host "error: blood build failed with exit code $code" -ForegroundColor Red
    exit $code
}

$Dist = Join-Path $Root "dist"
Write-Host "==> Staging $Dist"
New-Item -ItemType Directory -Force -Path $Dist | Out-Null
Copy-Item -Force -LiteralPath $OutPath -Destination (Join-Path $Dist (Split-Path -Leaf $OutPath))

function Find-Tool {
    param([string]$Name)
    foreach ($candidate in @($Name, "$Name.exe")) {
        $cmd = Get-Command $candidate -ErrorAction SilentlyContinue
        if ($cmd -and $cmd.Source) { return $cmd.Source }
    }
    return $null
}

foreach ($tool in @("ffmpeg", "ffprobe")) {
    $src = Find-Tool $tool
    if ($src) {
        Copy-Item -Force -LiteralPath $src -Destination (Join-Path $Dist "$tool.exe")
    } else {
        Write-Warning "$tool.exe not found on PATH; it will fall back to PATH or SILLY_* overrides at runtime."
    }
}

Write-Host ""
Write-Host "Done: $OutPath"
Write-Host "Staged: $Dist"
