' dsh-approval-notify protocol handler (wscript.exe, no console window)
'
' Invoked by the custom dshapprove:// protocol. URL forms:
'   dshapprove://approve?id=appr-xxx&token=yyy   -> allow this approval
'   dshapprove://reject?id=appr-xxx&token=yyy    -> reject this approval
'   dshapprove://focus                           -> bring the app window to front
'
' Windows normalizes the URL to dshapprove://approve/?id=... (an extra slash
' after the authority), so trailing slashes are trimmed from the action.
'
' approve/reject are forwarded to the plugin's 127.0.0.1:3098 endpoint with
' curl; the per-request token stops other local programs from forging a result.
' focus is handled in-process: wscript was started by the user's click on the
' notification button, so it holds the foreground activation right - handing the
' job to a child process or to the local HTTP endpoint would lose it.
'
' This file must stay pure ASCII: Windows Script Host reads a BOM-less file as
' ANSI, so non-ASCII comments would corrupt the script.
Option Explicit

Dim raw, action, query, sh, url
raw = WScript.Arguments(0)
raw = Replace(raw, "dshapprove://", "")

Dim q
q = InStr(raw, "?")
If q > 0 Then
  action = Left(raw, q - 1)
  query = Mid(raw, q + 1)
Else
  action = raw
  query = ""
End If

' Trim the trailing slash left by URL normalization.
Do While Right(action, 1) = "/"
  action = Left(action, Len(action) - 1)
Loop

Set sh = CreateObject("WScript.Shell")

If action = "focus" Then
  FocusApp
ElseIf (action = "approve" Or action = "reject") And query <> "" Then
  url = "http://127.0.0.1:3098/" & action & "?" & query
  sh.Run "curl.exe -s """ & url & """", 0, False
End If

' Activate the Harness main window. VBScript cannot call Win32, so the real
' work happens in focus.ps1 next to this script (Alt unlock + SetForegroundWindow);
' AppActivate was tried first and does not focus the window in practice.
Sub FocusApp()
  Dim fso, dir, script, cmd, rc
  On Error Resume Next
  Set fso = CreateObject("Scripting.FileSystemObject")
  dir = fso.GetParentFolderName(WScript.ScriptFullName)
  script = dir & "\focus.ps1"
  cmd = "powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & script & """"
  rc = sh.Run(cmd, 0, True)
  LogLine "focus: rc=" & rc
  On Error GoTo 0
End Sub

' Append one diagnostic line to the plugin log; failures never block the action.
' The path is resolved at run time so the plugin works on any machine.
Sub LogLine(msg)
  On Error Resume Next
  Dim fso, f, logPath
  Set fso = CreateObject("Scripting.FileSystemObject")
  logPath = sh.ExpandEnvironmentStrings("%USERPROFILE%") & "\.dsh\approval-notify.log"
  Set f = fso.OpenTextFile(logPath, 8, True)
  f.WriteLine "vbs " & msg
  f.Close
  On Error GoTo 0
End Sub
