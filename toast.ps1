# dsh-approval-notify - toast renderer.
#
# The plugin hands over one UTF-8 JSON document and receives a one-word verdict.
# Both may travel through files (preferred) or through stdin/stdout:
#
#   -PayloadFile <path>  read the JSON payload from this file
#                        (otherwise read it from stdin)
#   -ResultFile  <path>  write the verdict to this file
#                        (otherwise print it to stdout)
#
# Payload:
#   { "appId": "...", "foregroundMatch": "...", "title": "...", "body": "...",
#     "actions": [ { "content": "Approve", "arguments": "dshapprove://approve?id=..&token=..",
#                    "type": "protocol" } ] }
#
# Action "type" is optional and defaults to "protocol":
#   protocol   - the arguments string is launched as a URI (dshapprove://...)
#   foreground - activates this app's AUMID in the foreground, exactly like
#                clicking the notification body; "arguments" is ignored
#
# Verdict (first token of the result):
#   SHOWN  a toast was raised
#   FRONT  the app is in the foreground; the in-app approval panel owns it
#   ERROR <message>   rendering failed
#
# Why files are preferred: a Node child process launched with piped stdio can be
# blocked by a restricted host (EPERM on named pipes), while stdio: 'ignore'
# plus result files always works. Writes are done atomically through a .tmp file
# so a reader never observes a half-written verdict.
#
# Behaviour:
#   1. Resolve the process owning the foreground window. When that process is the
#      Harness itself, the app is in the foreground: report FRONT so the in-app
#      approval panel keeps ownership and no duplicate prompt appears.
#   2. Otherwise raise a ToastGeneric notification through WinRT. A non-empty
#      "actions" list becomes buttons: "protocol" buttons run their URI without
#      activating the app, "foreground" buttons activate the app.
#   3. Report SHOWN on success.
#
# This file is deliberately ASCII-only and must stay that way: Windows
# PowerShell 5.1 reads a BOM-less script as ANSI, so non-ASCII text here would
# corrupt both the comments and the script. All localized text arrives in the
# JSON payload instead.
param(
  [string]$PayloadFile = '',
  [string]$ResultFile = ''
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)

function Publish([string]$verdict) {
  if ([string]::IsNullOrEmpty($ResultFile)) {
    Write-Output $verdict
    return
  }
  try {
    $tmp = $ResultFile + '.tmp'
    [System.IO.File]::WriteAllText($tmp, $verdict, (New-Object System.Text.UTF8Encoding($false)))
    if ([System.IO.File]::Exists($ResultFile)) { [System.IO.File]::Delete($ResultFile) }
    [System.IO.File]::Move($tmp, $ResultFile)
  } catch {
    # Last resort: a verdict the caller can still read.
    [System.IO.File]::WriteAllText($ResultFile, $verdict, (New-Object System.Text.UTF8Encoding($false)))
  }
}

function Fail([string]$message) {
  Publish ('ERROR ' + $message)
  exit 3
}

# ---- payload -----------------------------------------------------------
$raw = ''
try {
  if (-not [string]::IsNullOrEmpty($PayloadFile)) {
    $raw = [System.IO.File]::ReadAllText($PayloadFile, (New-Object System.Text.UTF8Encoding($false)))
  } else {
    $stdin = [Console]::OpenStandardInput()
    $reader = New-Object System.IO.StreamReader($stdin, (New-Object System.Text.UTF8Encoding($false)))
    $raw = $reader.ReadToEnd()
    $reader.Close()
  }
} catch {
  Fail ("cannot read payload: " + $_.Exception.Message)
}

if ([string]::IsNullOrWhiteSpace($raw)) { Fail 'empty payload' }

try {
  $payload = $raw | ConvertFrom-Json
} catch {
  Fail ("bad json: " + $_.Exception.Message)
}

# ---- foreground decision ----------------------------------------------
# Read the foreground window's owning process and compare it with the Harness.
# Process name/path beats window title, whose text is just the session name.
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class DshFg {
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
}
"@

$isForeground = $false
try {
  $hWnd = [DshFg]::GetForegroundWindow()
  if ($hWnd -ne [IntPtr]::Zero) {
    [uint32]$fgPid = 0
    [DshFg]::GetWindowThreadProcessId($hWnd, [ref]$fgPid) | Out-Null
    if ($fgPid -ne 0) {
      $fg = Get-Process -Id $fgPid -ErrorAction SilentlyContinue
      if ($fg -ne $null) {
        $match = [string]$payload.foregroundMatch
        $nameOk = ($fg.ProcessName -eq 'DeepSeek Harness') -or ($fg.ProcessName -like '*dsh*')
        $pathOk = $true
        if (-not [string]::IsNullOrEmpty($match)) {
          $path = ''
          try { $path = [string]$fg.Path } catch { $path = '' }
          $pathOk = ($path -ne '') -and ($path.ToLower().Contains($match.ToLower()))
        }
        # The host process that launched this script holds a foreground window
        # too (the terminal it runs in); treat that as foreground, not background.
        $parentOk = ($fg.Id -eq $PID) -or ($fg.ProcessName -eq 'node')
        $isForeground = ($nameOk -and $pathOk) -or $parentOk
      }
    }
  }
} catch {
  # A failed probe means "not foreground": an extra notification beats a missed
  # approval, and the in-app panel still owns the request either way.
  $isForeground = $false
}

if ($isForeground) {
  Publish 'FRONT'
  exit 0
}

# ---- raise the toast ---------------------------------------------------
function Xml([string]$text) {
  return [System.Security.SecurityElement]::Escape([string]$text)
}

try {
  [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
  [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null
} catch {
  Fail ("WinRT unavailable: " + $_.Exception.Message)
}

$title = Xml $payload.title
$body = Xml $payload.body
# ToastGeneric line breaks are expressed as the &#10; entity.
$body = $body -replace "`r`n", '&#10;' -replace "`n", '&#10;'

$actionXml = ''
if ($payload.actions -ne $null -and @($payload.actions).Count -gt 0) {
  $parts = @()
  foreach ($a in @($payload.actions)) {
    $content = Xml $a.content
    $args = Xml $a.arguments
    $kind = 'protocol'
    if (-not [string]::IsNullOrEmpty([string]$a.type)) { $kind = [string]$a.type }
    if ($kind -ne 'foreground') { $kind = 'protocol' }
    $parts += ('    <action activationType="' + $kind + '" arguments="' + $args + '" content="' + $content + '" />')
  }
  $actionXml = "  <actions>`n" + ($parts -join "`n") + "`n  </actions>"
}

$xml = @"
<toast activationType="protocol" scenario="reminder">
  <visual>
    <binding template="ToastGeneric">
      <text>$title</text>
      <text>$body</text>
    </binding>
  </visual>
$actionXml
</toast>
"@

try {
  $doc = New-Object Windows.Data.Xml.Dom.XmlDocument
  $doc.LoadXml($xml)
  $toast = New-Object Windows.UI.Notifications.ToastNotification $doc
  $notifier = [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier([string]$payload.appId)
  $notifier.Show($toast)
  Publish 'SHOWN'
  exit 0
} catch {
  Fail ("toast failed: " + $_.Exception.Message)
}
