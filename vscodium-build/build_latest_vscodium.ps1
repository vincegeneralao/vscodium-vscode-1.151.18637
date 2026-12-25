<#
.SYNOPSIS
  VSCodium auto-updater: fetches the LATEST stable VS Code, re-applies the VSCodium
  customization patch on top of it, and builds the Windows installers
  (system + user Setup .exe, portable zip, REH, REH-web, CLI).

.DESCRIPTION
  Companion to the ported tree in D:\vscodium_build\name_using_latest_vscode
  (GitHub: vincegeneralao/vscodium-vscode-1.151.18637).
  The "VSCodium customizations" for VS Code 1.151.1 are captured as a diff
  (vscodium\vscode\vscodium-build\customizations-1.151.1.patch) taken between
  pristine upstream source and our patched tree. This script:

    1. Resolves the latest stable VS Code (update.code.visualstudio.com,
       fallback: GitHub releases/latest).
    2. Shallow-fetches that tag/commit into the local vscode clone.
    3. Creates branch port-<version> and applies the customization patch with
       3-way merge. If upstream moved too much, it stops and lists the exact
       conflicting files instead of building something broken.
    4. Rewrites hard-coded release stamps, regenerates dev\build.env
       (RELEASE_VERSION = <version> + day-of-year*24 + hour, like VSCodium CI).
    5. pnpm install; auto-adds any newly-pinned native packages to
       pnpm-workspace.yaml allowBuilds and retries once.
    6. Runs the full VSCodium build via run_build.sh, logging to build.log.
    7. Lists the produced installers in vscodium\assets\.

  Re-porting a *new* major may need manual conflict fixes (8-major jumps broke
  APIs before). The script never silently builds a broken tree.

.EXAMPLE
  .\build_latest_vscodium.ps1                 # latest stable, full build
  .\build_latest_vscodium.ps1 -DryRun         # only report what would happen
  .\build_latest_vscodium.ps1 -Version 1.152.0 -Force
#>
[CmdletBinding()]
param(
    [string]$Version   = '',   # pin VS Code version (default: latest stable)
    [string]$Commit    = '',   # optional commit override for that version
    [switch]$DryRun,
    [switch]$SkipInstall,
    [switch]$Force,            # rebuild even when already on latest
    [string]$Workspace = 'D:\vscodium_build\name_using_latest_vscode'
)

$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------- toolchain
$Root     = $Workspace
$Vscodium = Join-Path $Root 'vscodium'
$Vscode   = Join-Path $Vscodium 'vscode'
$BuildEnv = Join-Path $Vscodium 'dev\build.env'
$PatchDir = Join-Path $Vscode 'vscodium-build'
$Git  = 'C:\Program Files\Git\cmd\git.exe'
$Bash = 'C:\Program Files\Git\bin\bash.exe'

$env:PATH = 'D:\vscodium_build\tools\node-v24.22.3-win-x64;' +
            'D:\vscodium_build\tools\bin;' +
            "$env:LOCALAPPDATA\Programs\Python\Python311;" +
            "$env:LOCALAPPDATA\Programs\Python\Python311\Scripts;" +
            "$env:USERPROFILE\.cargo\bin;" +
            "$env:LOCALAPPDATA\Programs\Inno Setup 6;" + $env:PATH

function Invoke-Git {
    param([Parameter(ValueFromRemainingArguments = $true)][string[]]$GitArgs)
    Write-Host "> git $($GitArgs -join ' ')"
    & $Git -C $Vscode @GitArgs
    if ($LASTEXITCODE -ne 0) { throw "git $($GitArgs -join ' ') failed (exit $LASTEXITCODE)" }
}

function Read-BuildEnvValue([string]$name) {
    if (-not (Test-Path $BuildEnv)) { return '' }
    $m = Select-String -Path $BuildEnv -Pattern ('^\s*' + $name + '=("*)(.*?)\1\s*$') | Select-Object -Last 1
    if ($m) { return $m.Matches[0].Groups[2].Value }
    return ''
}

# --------------------------------------------------- 1. latest VS Code stable
Write-Host '== 1. Resolving latest stable VS Code ==' -ForegroundColor Cyan
$latestVer   = $Version
$latestCmt   = $Commit
$baseRefName = ''

if (-not $latestVer) {
    try {
        $u = Invoke-RestMethod 'https://update.code.visualstudio.com/api/update/win32-x64/stable/latest' -TimeoutSec 30
        $latestVer = $u.productVersion
        if (-not $latestCmt) { $latestCmt = $u.version }
    } catch { Write-Warning "update API failed: $($_.Exception.Message)" }
}
if (-not $latestVer) {
    $rel = Invoke-RestMethod 'https://api.github.com/repos/microsoft/vscode/releases/latest' `
            -Headers @{ 'User-Agent' = 'vscodium-auto-update' } -TimeoutSec 30
    $latestVer = $rel.tag_name
}
Write-Host "   latest stable : $latestVer"
Write-Host "   build commit  : $(if ($latestCmt) { $latestCmt } else { '<resolve from tag>' })"

$currentVer   = Read-BuildEnvValue 'MS_TAG'
$currentStamp = Read-BuildEnvValue 'RELEASE_VERSION'
Write-Host "   current build : $(if ($currentVer) { $currentVer } else { '<none>' }) (release $currentStamp)"

if (-not $Force -and $currentVer -eq $latestVer) {
    Write-Host 'Already on the latest VS Code. Use -Force to rebuild anyway.' -ForegroundColor Green
    exit 0
}

# release stamp like VSCodium CI: day-of-year * 24 + hour
$now = Get-Date
$timePatch = ($now.DayOfYear * 24) + $now.Hour
$release   = "$latestVer$timePatch"

if ($DryRun) {
    Write-Host ''
    Write-Host "DRY RUN. Would do:" -ForegroundColor Yellow
    Write-Host "  git fetch --depth 1 origin tag $latestVer   (or commit $latestCmt)"
    Write-Host "  git checkout -B port-$latestVer <that ref>"
    Write-Host "  git apply --3way vscodium-build\customizations-1.151.1.patch"
    Write-Host "  rewrite release stamp '$currentStamp' -> '$release' in tracked files"
    Write-Host "  write dev\build.env (MS_TAG=$latestVer RELEASE_VERSION=$release)"
    Write-Host "  pnpm install (+ allowBuilds auto-pin), then run_build.sh"
    Write-Host "  artifacts -> $Vscodium\assets\*-$release.*"
    exit 0
}

# ------------------------------------------------------ 2. fetch new baseline
Write-Host '== 2. Fetching upstream baseline ==' -ForegroundColor Cyan
$baseRef = $null
try {
    Invoke-Git fetch --depth 1 "origin" "refs/tags/${latestVer}:refs/tags/${latestVer}"
    $baseRef = "refs/tags/$latestVer"
} catch {
    if (-not $latestCmt) { throw "tag $latestVer not found and no commit given; pass -Version/-Commit" }
    Invoke-Git fetch --depth 1 origin $latestCmt
    $baseRef = $latestCmt
}

# ------------------------------------------------- 3. port the customizations
Write-Host '== 3. Porting VSCodium customizations ==' -ForegroundColor Cyan
Invoke-Git checkout -q -B "port-$latestVer" $baseRef
Invoke-Git clean -fdq -e node_modules -- src build extensions cli resources

# newest customization patch shipped with the repo
$patchFile = Get-ChildItem (Join-Path $PatchDir 'customizations-*.patch') | Sort-Object Name | Select-Object -Last 1
if (-not $patchFile) { throw "no customization patch found in $PatchDir" }
Write-Host "   using patch: $($patchFile.Name)"

& $Git -C $Vscode apply --3way $patchFile.FullName
if ($LASTEXITCODE -ne 0) {
    $conflicts = & $Git -C $Vscode diff --name-only --diff-filter=U
    Write-Host ''
    Write-Host "PORT DID NOT APPLY CLEANLY onto $latestVer — no build was started." -ForegroundColor Red
    if ($conflicts) {
        Write-Host 'Conflicting files (resolve in the vscode repo, then rerun with -Force -SkipInstall or run run_build.sh manually):' -ForegroundColor Red
        $conflicts | ForEach-Object { Write-Host "  $_" }
    }
    exit 2
}
Invoke-Git add -A
Invoke-Git commit -q -m "port VSCodium customizations onto VS Code $latestVer (automated re-port)"

# --------------------------------- 4. hard-coded release stamps + build.env
Write-Host '== 4. Updating release stamps and build.env ==' -ForegroundColor Cyan
if ($currentStamp -and $currentStamp -ne $release) {
    $stamped = & $Git -C $Vscode grep -l $currentStamp -- 'build' 'cli' 'buildfile.json' 'product.json' 2>$null
    foreach ($f in @($stamped | Where-Object { $_ })) {
        $p = Join-Path $Vscode ($f -replace '/', '\')
        $c = Get-Content -Raw -LiteralPath $p
        if ($c -and $c.Contains($currentStamp)) {
            Set-Content -LiteralPath $p -Value ($c -replace [regex]::Escape($currentStamp), $release) -NoNewline
            Write-Host "   stamp updated: $f"
        }
    }
    Invoke-Git add -u
    Invoke-Git commit -q -m "release stamps $currentStamp -> $release"
}

$buildCommit = if ($latestCmt) { $latestCmt } else { (Invoke-Git rev-parse $baseRef).Trim() }
@"
MS_TAG="$latestVer"
MS_COMMIT="$buildCommit"
RELEASE_VERSION="$release"
BUILD_SOURCEVERSION="$buildCommit"
"@ | Set-Content -Encoding ascii $BuildEnv
Write-Host "   dev\build.env: MS_TAG=$latestVer RELEASE_VERSION=$release"

$nvmrc = Join-Path $Vscode '.nvmrc'
if ((Test-Path $nvmrc) -and ((Get-Content $nvmrc -First 1).Trim() -notmatch '^24\.')) {
    Write-Warning ".nvmrc now wants Node $(Get-Content $nvmrc -First 1). Installed is 24.22.3 — build may need a newer Node."
}

# ----------------------------------------------------------- 5. pnpm install
Write-Host '== 5. pnpm install ==' -ForegroundColor Cyan
if (-not $SkipInstall) {
    $wsYaml = Join-Path $Vscode 'pnpm-workspace.yaml'
    Push-Location $Vscode
    try {
        $installLog = & pnpm install --reporter=appendonly 2>&1 | Tee-Object -FilePath (Join-Path $Root 'pnpm-install.log')
        $ignoredLine = ($installLog | Select-String 'Ignored build scripts: (.+)' | Select-Object -Last 1)
        if ($ignoredLine) {
            $tokens = $ignoredLine.Matches[0].Groups[1].Value -split ',\s*' | ForEach-Object { ($_ -replace '\s+and\s+', ',' ).Trim().TrimEnd('.') } | Where-Object { $_ -match '@?[\w@/\.-]+@[\w\.\-]+' }
            $yaml = Get-Content $wsYaml
            $added = $false
            foreach ($tok in ($tokens | Sort-Object -Unique)) {
                $pkg = $tok -replace '@[^@]+$',''   # strip version suffix
                if (-not ($yaml | Select-String ([regex]::Escape($pkg) + '@'))) {
                    Write-Host "   pinning allowBuilds: $tok"
                    $yaml = $yaml -replace '(?m)^(allowBuilds:)$', "`$1`n  '$tok': true"
                    $added = $true
                }
            }
            if ($added) {
                Set-Content -Encoding ascii $wsYaml $yaml
                Write-Host '   re-running pnpm install with new allowBuilds pins...'
                pnpm install --reporter=appendonly 2>&1 | Tee-Object -FilePath (Join-Path $Root 'pnpm-install.log') -Append
                if ($LASTEXITCODE -ne 0) { throw "pnpm install (retry) failed" }
                Invoke-Git add pnpm-workspace.yaml
                Invoke-Git commit -q -m "allowBuilds: auto-pin native packages for $latestVer"
            }
        }
    } finally { Pop-Location }
} else {
    Write-Host '   (skipped via -SkipInstall)'
}

# --------------------------------------------------------------- 6. build
Write-Host '== 6. Building (dev/build.sh -s -p via run_build.sh) ==' -ForegroundColor Cyan
Write-Host '   this takes ~40-70 min; live log: vscodium\build.log'
$rootUnix = ($Root -replace '\\', '/') -replace '^D:', '/d'
& $Bash -lc "cd '$rootUnix' && ./run_build.sh"
if ($LASTEXITCODE -ne 0) { throw "build failed (exit $LASTEXITCODE) — inspect $Vscodium\build.log" }

# ------------------------------------------------------------- 7. artifacts
Write-Host '== 7. Artifacts ==' -ForegroundColor Green
Get-ChildItem (Join-Path $Vscodium 'assets') | Sort-Object LastWriteTime |
    ForEach-Object { '{0,12:N0} KB  {1}' -f ($_.Length/1KB), $_.Name }
Write-Host ''
Write-Host "Done: VSCodium $release from VS Code $latestVer." -ForegroundColor Green
