# dsh-approval-notify - one-time setup (run once, elevated).
#
# These are the steps this plugin cannot perform for itself from inside a
# sandboxed Harness session:
#
#   1. Register the toast AppUserModelID. Without it CreateToastNotifier fails
#      with 0x80073D54 "The process has no package identity" and NO toast can be
#      shown at all - this is the single hard prerequisite.
#   2. Point the dshapprove:// protocol at this plugin's handler, so the toast
#      buttons call back into the plugin.
#   3. Wire the toast body click to the desktop app (CustomActivator).
#   4. Optionally grant a loopback exemption for the AUMID.
#
# Installing the plugin itself is NOT done here: add it as a bundle from
# Plugins > Add plugin > this directory, which registers it in the profile
# properly. The old manual profile wiring (junction + hand-written patch row)
# is still available behind -LegacyProfileWiring for setups that cannot use the
# plugin manager; do not combine it with a manager-installed copy.
#
# Idempotent: safe to re-run after moving the plugin or upgrading the app.
#
# Usage (elevated PowerShell):
#   powershell -NoProfile -ExecutionPolicy Bypass -File setup.ps1
#
# This file is ASCII-only on purpose: Windows PowerShell 5.1 reads a BOM-less
# script as ANSI, so non-ASCII text here would corrupt the script. The one
# localized YAML comment this script writes is carried as base64 and decoded to
# UTF-8 bytes, so the written file is valid UTF-8 regardless of this file's
# encoding.
param(
  [string]$PluginDir = (Split-Path -Parent $MyInvocation.MyCommand.Path),
  [string]$AppId = 'com.dsh.desktop',
  [string]$DisplayName = 'DeepSeek Harness',
  [string]$Profile = 'desktop',
  [int]$Port = 3098,
  [string]$ActivatorGuid = '{8F5C6D6E-3B2A-4C1D-9E77-2A5B7C9D0E11}',
  [switch]$SkipLoopback,
  [switch]$LegacyProfileWiring
)

$ErrorActionPreference = 'Stop'

function Info($m) { Write-Host "[dsh-approval-notify] $m" }
function Step($m) { Write-Host ""; Write-Host "== $m" -ForegroundColor Cyan }

# ---- 0. sanity ---------------------------------------------------------
Step "checking plugin files"
foreach ($f in @('index.js', 'toast.ps1', 'approve-handler.vbs', 'package.json')) {
  $p = Join-Path $PluginDir $f
  if (-not (Test-Path -LiteralPath $p)) { throw "missing plugin file: $p" }
}
Info "plugin dir: $PluginDir"

if ($env:DSH_HOME) { $dshHome = $env:DSH_HOME } else { $dshHome = Join-Path $env:USERPROFILE '.dsh' }
Info "DSH_HOME  : $dshHome"

# ---- 1. toast AppUserModelID ------------------------------------------
Step "registering toast AppUserModelID: $AppId"
$aumidKey = "HKCU:\Software\Classes\AppUserModelId\$AppId"
if (-not (Test-Path $aumidKey)) { New-Item -Path $aumidKey -Force | Out-Null }
New-ItemProperty -Path $aumidKey -Name 'DisplayName' -Value $DisplayName -PropertyType String -Force | Out-Null
New-ItemProperty -Path $aumidKey -Name 'IconBackgroundColor' -Value 'FF1F6FEB' -PropertyType String -Force | Out-Null
# CustomActivator lets a click on the toast BODY return to the desktop app.
# Windows resolves the guid through HKCU\Software\Classes\AppID\<guid>.
if (-not (Get-ItemProperty -Path $aumidKey -Name 'CustomActivator' -ErrorAction SilentlyContinue)) {
  New-ItemProperty -Path $aumidKey -Name 'CustomActivator' -Value $ActivatorGuid -PropertyType String -Force | Out-Null
  Info "CustomActivator = $ActivatorGuid"
} else {
  Info "CustomActivator already present - left untouched"
}
Info "AUMID registered."

# ---- 2. dshapprove:// protocol ----------------------------------------
Step "registering dshapprove:// protocol"
$handler = Join-Path $PluginDir 'approve-handler.vbs'
$command = 'wscript.exe "' + $handler + '" "%1"'
foreach ($k in @('HKCU:\Software\Classes\dshapprove', 'HKCU:\Software\Classes\dshapprove\shell\open\command')) {
  if (-not (Test-Path $k)) { New-Item -Path $k -Force | Out-Null }
}
New-ItemProperty -Path 'HKCU:\Software\Classes\dshapprove' -Name '(default)' -Value 'URL:DSHApprove' -PropertyType String -Force | Out-Null
New-ItemProperty -Path 'HKCU:\Software\Classes\dshapprove' -Name 'URL Protocol' -Value '' -PropertyType String -Force | Out-Null
New-ItemProperty -Path 'HKCU:\Software\Classes\dshapprove\shell\open\command' -Name '(default)' -Value $command -PropertyType String -Force | Out-Null
Info "protocol -> $command"

# ---- 3. toast body-click activation ------------------------------------
Step "wiring toast body-click activation"
$appExe = $null
foreach ($root in @('D:\DSH', (Join-Path $env:LOCALAPPDATA 'Programs'), $env:ProgramFiles)) {
  if (-not (Test-Path -LiteralPath $root)) { continue }
  $hit = Get-ChildItem -LiteralPath $root -Filter '*.exe' -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -like '*Harness*' -or $_.Name -like '*dsh*' } |
    Select-Object -First 1
  if ($hit) { $appExe = $hit; break }
}
if ($appExe) {
  $appIdKey = "HKCU:\Software\Classes\AppID\$ActivatorGuid"
  if (-not (Test-Path $appIdKey)) { New-Item -Path $appIdKey -Force | Out-Null }
  New-ItemProperty -Path $appIdKey -Name 'AppUserModelID' -Value $AppId -PropertyType String -Force | Out-Null
  New-ItemProperty -Path $appIdKey -Name 'Executable' -Value $appExe.FullName -PropertyType String -Force | Out-Null
  Info "activator exe = $($appExe.FullName)"
} else {
  Info "desktop app exe not found; body click falls back to Windows default. Buttons still work."
}

# ---- 4./5. legacy manual profile wiring (opt-in) -----------------------
if ($LegacyProfileWiring) {
Step "linking the plugin into shared profile node_modules"
$sharedModules = Join-Path $dshHome 'profiles\node_modules'
if (-not (Test-Path -LiteralPath $sharedModules)) { New-Item -Path $sharedModules -ItemType Directory -Force | Out-Null }
$link = Join-Path $sharedModules 'dsh-approval-notify'

if (Test-Path -LiteralPath $link) {
  $item = Get-Item -LiteralPath $link -Force
  if ($item.LinkType) {
    Info "existing link found; recreating"
    [System.IO.Directory]::Delete($link, $false)
  } else {
    $backup = $link + '.bak-' + (Get-Date -Format yyyyMMdd-HHmmss)
    Info "existing real directory moved to $backup"
    Move-Item -LiteralPath $link -Destination $backup
  }
}
New-Item -ItemType Junction -Path $link -Target $PluginDir | Out-Null
Info "junction: $link -> $PluginDir"

# ---- 5. insert the plugin row into the profile patch ------------------
Step "updating profile patch: $Profile"
$profileDir = Join-Path $dshHome "profiles\$Profile"
$patchPath = Join-Path $profileDir 'cordis.patch.yml'
if (-not (Test-Path -LiteralPath $patchPath)) { throw "profile patch not found: $patchPath" }

$text = Get-Content -LiteralPath $patchPath -Raw -Encoding UTF8
if ($text -match 'dsh-approval-notify') {
  Info "row already present - patch left untouched"
} else {
  Copy-Item -LiteralPath $patchPath -Destination ($patchPath + '.bak-' + (Get-Date -Format yyyyMMdd-HHmmss)) -Force

  # Base64 of the UTF-8 Chinese comment line, so this ASCII-only script still
  # writes correctly encoded UTF-8 into the YAML.
  #   "# background toast with in-place approval (approve / reject)"
  $commentB64 = 'IyDlkI7lj7Dml7blvLkgV2luZG93cyDljp/nlJ8gdG9hc3TvvIzlj6/nm7TmjqXlnKjlvLnnqpfkuIrlrqHmibnvvIjlkIzmhI8gLyDmi5Lnu53vvInjgII='
  $comment = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($commentB64))

  $block = @"
$comment
- insert:
    - id: approval-notify
      name: 'dsh-approval-notify'
      config:
        listenPort: $Port

"@
  # Prepend and write as UTF-8. No BOM: the Node-side YAML loader must not see
  # a stray character, and PowerShell 5.1 reads it back via -Encoding UTF8.
  $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
  [System.IO.File]::WriteAllText($patchPath, $block + $text, $utf8NoBom)
  Info "inserted approval-notify row at the top of the patch"
}
} # end LegacyProfileWiring

# ---- 6. optional loopback exemption -----------------------------------
if (-not $SkipLoopback) {
  Step "granting loopback exemption (optional)"
  try {
    CheckNetIsolation.exe LoopbackExempt -a -n=$AppId | Out-Null
    Info "loopback exemption added for $AppId"
  } catch {
    Info "loopback exemption skipped: $($_.Exception.Message)"
  }
}

Step "done"
Info "Registration done. Install the plugin itself with Plugins > Add plugin > this directory."
Info "Restart the DeepSeek Harness desktop app so the profile recomposes."
Info "Then trigger any request that needs approval while the window is in the background."
