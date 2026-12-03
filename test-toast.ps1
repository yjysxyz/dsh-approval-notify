# dsh-approval-notify - manual toast check.
#
# Raises one toast through toast.ps1 with a representative approval payload, so
# the visual result can be confirmed without waiting for a real approval:
# non-ASCII text, the two buttons, and the protocol arguments on each button.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File test-toast.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File test-toast.ps1 -SkipForeground
#
# -SkipForeground sets foregroundMatch to a string that can never match, so the
# foreground guard always reports "not foreground" and the toast is raised even
# while the app owns the foreground window.
#
# ASCII-only on purpose: Windows PowerShell 5.1 reads a BOM-less script as ANSI.
param(
  [switch]$SkipForeground,
  [string]$AppId = 'com.dsh.desktop'
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$toastScript = Join-Path $here 'toast.ps1'
if (-not (Test-Path -LiteralPath $toastScript)) { throw "toast.ps1 not found next to this script" }

$stamp = [Guid]::NewGuid().ToString('N')
$payloadFile = Join-Path $env:TEMP "dsh-toast-test-$stamp.json"
$resultFile = Join-Path $env:TEMP "dsh-toast-test-$stamp.txt"

# Non-ASCII text on purpose, to prove the JSON path is UTF-8 end to end.
$title = [char]0x6D4B + [char]0x8BD5 + [char]0x5BA1 + [char]0x6279 + [char]0x901A + [char]0x77E5
$approve = [char]0x540C + [char]0x610F
$reject = [char]0x62D2 + [char]0x7EDD
$toolLabel = [char]0x5DE5 + [char]0x5177
$reasonLabel = [char]0x539F + [char]0x56E0
$reasonText = [char]0x9700 + [char]0x8981 + [char]0x6388 + [char]0x6743 + [char]0x6267 + [char]0x884C + [char]0x547D + [char]0x4EE4

$match = if ($SkipForeground) { 'this-never-matches-any-process' } else { 'DeepSeek Harness' }

$payload = [ordered]@{
  appId = $AppId
  foregroundMatch = $match
  title = $title
  body = ($toolLabel + ': pwsh' + "`n" + $reasonLabel + ': ' + $reasonText)
  actions = @(
    [ordered]@{ content = $approve; arguments = 'dshapprove://approve?id=test-1&token=testtoken' },
    [ordered]@{ content = $reject;  arguments = 'dshapprove://reject?id=test-1&token=testtoken' }
  )
}

$utf8 = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText($payloadFile, ($payload | ConvertTo-Json -Depth 5 -Compress), $utf8)

Write-Output "payload : $payloadFile"
Write-Output "result  : $resultFile"
Write-Output "running : toast.ps1"

& powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $toastScript -PayloadFile $payloadFile -ResultFile $resultFile
$code = $LASTEXITCODE

$verdict = if (Test-Path -LiteralPath $resultFile) { [System.IO.File]::ReadAllText($resultFile, $utf8).Trim() } else { '<no result file>' }
Write-Output "exit    : $code"
Write-Output "verdict : $verdict"

if ($verdict -like 'ERROR*' -and $verdict -like '*0x80073D54*') {
  Write-Output ''
  Write-Output 'HINT: the toast AppUserModelID is not registered, so Windows refuses to'
  Write-Output '      create the notifier. Run setup.ps1 once (elevated) and retry.'
}

Remove-Item -LiteralPath $payloadFile -Force -ErrorAction SilentlyContinue
if ($verdict -notlike 'SHOWN*') { exit 1 }
exit 0
