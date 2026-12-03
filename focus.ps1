# dsh-approval-notify - bring the Harness main window back to the foreground.
#
# Why this is a separate script: VBScript cannot call Win32 directly, and
# WScript.Shell.AppActivate is unreliable from a background protocol handler
# (it reports True but the window only gets restored, not focused). Pressing and
# releasing Alt clears the Windows foreground lock, which is what makes the
# following SetForegroundWindow succeed; measured working with the window
# minimized and the caller in the background.
#
# Exit codes: 0 already focused or focused, 1 focus refused, 2 no window found.
#
# This file must stay pure ASCII: Windows PowerShell 5.1 reads a BOM-less file
# as ANSI, so non-ASCII comments would corrupt the script.
param(
  [string]$ProcessName = 'DeepSeek Harness'
)

$ErrorActionPreference = 'Stop'

Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class DshFocus {
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int c);
  [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr h);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] public static extern void keybd_event(byte bVk, byte bScan, uint dwFlags, UIntPtr dwExtraInfo);
}
"@

$target = @(Get-Process -Name $ProcessName -ErrorAction SilentlyContinue |
  Where-Object { $_.MainWindowHandle -ne [IntPtr]::Zero })[0]

if ($null -eq $target) { exit 2 }

$h = $target.MainWindowHandle

# Already in front? Compare the foreground window's process, not the handle: the
# focused window may be a child of the main window, which would look different.
[uint32]$fgPid = 0
[void][DshFocus]::GetWindowThreadProcessId([DshFocus]::GetForegroundWindow(), [ref]$fgPid)
if ($fgPid -eq $target.Id) { exit 0 }

# SW_RESTORE (9) also un-minimizes the window.
[void][DshFocus]::ShowWindow($h, 9)

# Alt press/release unlocks SetForegroundWindow for a background caller.
[DshFocus]::keybd_event(0x12, 0, 0, [UIntPtr]::Zero)
[DshFocus]::keybd_event(0x12, 0, 2, [UIntPtr]::Zero)
Start-Sleep -Milliseconds 80

[void][DshFocus]::BringWindowToTop($h)
if ([DshFocus]::SetForegroundWindow($h)) { exit 0 }
exit 1
