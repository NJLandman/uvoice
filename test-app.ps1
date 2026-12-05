$ErrorActionPreference = 'Stop'
$root = (Split-Path -Parent $MyInvocation.MyCommand.Path)
$exe = Join-Path $root 'uVoiceApp.exe'
$jfk = Join-Path $root 'samples\jfk.wav'
$shot = Join-Path $root 'logs\uvoice-app.png'
New-Item -ItemType Directory -Force -Path (Join-Path $root 'logs') | Out-Null

Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms

Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class UVoiceWin {
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT r);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint uFlags);
  [DllImport("user32.dll")] public static extern IntPtr SendMessage(IntPtr hWnd, int msg, IntPtr wParam, IntPtr lParam);
  [DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="SendMessage")] public static extern IntPtr SendMessageText(IntPtr hWnd, int msg, IntPtr wParam, string lParam);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr hWnd, System.Text.StringBuilder lpString, int nMaxCount);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowTextLength(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint dwFlags, uint dx, uint dy, uint dwData, UIntPtr extra);
  public const int BM_CLICK = 0x00F5;
  public static void ClickAt(int x, int y) {
    SetCursorPos(x, y);
    mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero);
    mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
  }
  public static void SetText(IntPtr h, string s) {
    SendMessageText(h, 0x000C, IntPtr.Zero, s);
  }
  public static string GetText(IntPtr h) {
    int len = GetWindowTextLength(h);
    var sb = new System.Text.StringBuilder(len + 1);
    GetWindowText(h, sb, sb.Capacity);
    return sb.ToString();
  }
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr h, EnumProc cb, IntPtr l);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, System.Text.StringBuilder s, int n);
  public static System.Collections.Generic.List<System.IntPtr> FindEdits(IntPtr parent) {
    var list = new System.Collections.Generic.List<System.IntPtr>();
    EnumProc cb = (h, l) => {
      var sb = new System.Text.StringBuilder(256);
      GetClassName(h, sb, 256);
      if (sb.ToString().IndexOf("EDIT") >= 0) list.Add(h);
      return true;
    };
    EnumChildWindows(parent, cb, IntPtr.Zero);
    return list;
  }
  public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }
}
"@

function Get-ByName($win, $name) {
  $c = New-Object System.Windows.Automation.PropertyCondition(
    [System.Windows.Automation.AutomationElement]::NameProperty, $name)
  return $win.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $c)
}

function Get-Edits($win) {
  $all = $win.FindAll([System.Windows.Automation.TreeScope]::Descendants,
    [System.Windows.Automation.Condition]::TrueCondition)
  $edits = @()
  foreach ($el in $all) {
    if ($el.Current.ClassName -like '*EDIT*') { $edits += $el }
  }
  return $edits
}

function Invoke-El($el, $label) {
  if (-not $el) { throw "control not found: $label" }
  $clicked = $false
  try {
    $p = $el.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern)
    $p.Invoke()
    $clicked = $true
  } catch {}
  if (-not $clicked) {
    $hwnd = [IntPtr]$el.Current.NativeWindowHandle
    if ($hwnd -ne [IntPtr]::Zero) {
      [UVoiceWin]::SendMessage($hwnd, 0x00F5, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null
      $clicked = $true
    }
  }
  if (-not $clicked) {
    $pt = $el.GetClickablePoint()
    [UVoiceWin]::ClickAt([int]$pt.X, [int]$pt.Y)
  }
  Write-Output "clicked $label"
}

function Get-WinFromProcess($proc) {
  $proc.Refresh()
  if ($proc.MainWindowHandle -eq [IntPtr]::Zero) { return $null }
  return [System.Windows.Automation.AutomationElement]::FromHandle($proc.MainWindowHandle)
}

function Get-Status($win) {
  foreach ($n in @('Running','Loading','Stopped')) {
    $el = Get-ByName $win $n
    if ($el) { return $n }
  }
  return ''
}

# Clean start
cmd.exe /c "`"$root\stop-uvoice.bat`"" | Out-Null
Get-Process uVoiceApp -ErrorAction SilentlyContinue | Stop-Process -Force
Start-Sleep -Seconds 1

Write-Output 'launching uVoiceApp.exe'
$proc = Start-Process -FilePath $exe -WorkingDirectory $root -ArgumentList @('--file', $jfk) -PassThru
$win = $null
for ($i = 0; $i -lt 30; $i++) {
  Start-Sleep -Milliseconds 400
  $win = Get-WinFromProcess $proc
  if ($win) { break }
}
if (-not $win) { throw 'uVoice window did not open' }
Write-Output ('window opened hwnd=' + $proc.MainWindowHandle)

[UVoiceWin]::ShowWindow($proc.MainWindowHandle, 9) | Out-Null
[UVoiceWin]::SetWindowPos($proc.MainWindowHandle, [IntPtr]::Zero, 80, 80, 0, 0, 0x0001 -bor 0x0040) | Out-Null
[UVoiceWin]::SetForegroundWindow($proc.MainWindowHandle) | Out-Null
Start-Sleep -Milliseconds 500

$win = Get-WinFromProcess $proc
Write-Output ('initial status: ' + (Get-Status $win))

$start = Get-ByName $win 'Start'
Invoke-El $start 'Start'

$ready = $false
for ($i = 0; $i -lt 90; $i++) {
  Start-Sleep -Seconds 1
  $win = Get-WinFromProcess $proc
  $name = Get-Status $win
  Write-Output ("status wait {0}: {1}" -f $i, $name)
  if ($name -eq 'Running') { $ready = $true; break }
}
if (-not $ready) { throw 'status did not turn Running' }
Write-Output 'status is Running (green)'

$win = Get-WinFromProcess $proc
Write-Output ('prefilled file via --file: ' + $jfk)

$tx = Get-ByName $win 'Transcribe'
Invoke-El $tx 'Transcribe'

$gotText = $false
$timing = ''
$transcript = ''
for ($i = 0; $i -lt 90; $i++) {
  Start-Sleep -Seconds 1
  $win = Get-WinFromProcess $proc
  $transcript = ''
  $editHwnds = [UVoiceWin]::FindEdits($proc.MainWindowHandle)
  if ($editHwnds.Count -ge 2) {
    $transcript = [UVoiceWin]::GetText($editHwnds[1])
  }
  $timing = ''
  $all = $win.FindAll([System.Windows.Automation.TreeScope]::Descendants,
    [System.Windows.Automation.Condition]::TrueCondition)
  foreach ($el in $all) {
    if ($el.Current.Name -like 'Took*') { $timing = $el.Current.Name; break }
  }
  if ($transcript -and $transcript.Length -gt 10 -and $timing) {
    $gotText = $true
    break
  }
  Write-Output ("transcribe wait {0}: len={1} timing='{2}' text='{3}'" -f $i, ($(if ($transcript) { $transcript.Length } else { 0 })), $timing, $transcript)
}
if (-not $gotText) { throw "transcribe did not finish. text='$transcript' timing='$timing'" }
Write-Output ('transcript: ' + $transcript)
Write-Output ('timing: ' + $timing)

# Screenshot
[UVoiceWin]::SetForegroundWindow($proc.MainWindowHandle) | Out-Null
Start-Sleep -Milliseconds 700
$r = New-Object UVoiceWin+RECT
if (-not [UVoiceWin]::GetWindowRect($proc.MainWindowHandle, [ref]$r)) { throw 'GetWindowRect failed' }
$w = $r.Right - $r.Left
$h = $r.Bottom - $r.Top
Write-Output ("window rect {0},{1} {2}x{3}" -f $r.Left, $r.Top, $w, $h)
$bmp = New-Object System.Drawing.Bitmap $w, $h
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.CopyFromScreen($r.Left, $r.Top, 0, 0, $bmp.Size)
$g.Dispose()
$bmp.Save($shot, [System.Drawing.Imaging.ImageFormat]::Png)
$bmp.Dispose()
Write-Output ("screenshot saved $shot bytes=" + (Get-Item $shot).Length)

# Stop, then close
$win = Get-WinFromProcess $proc
$stop = Get-ByName $win 'Stop'
Invoke-El $stop 'Stop'
$stopped = $false
for ($i = 0; $i -lt 20; $i++) {
  Start-Sleep -Milliseconds 500
  $win = Get-WinFromProcess $proc
  if ((Get-Status $win) -eq 'Stopped') { $stopped = $true; break }
}
Write-Output ("stopped in UI: $stopped")

$proc.CloseMainWindow() | Out-Null
$proc.WaitForExit(8000) | Out-Null
if (-not $proc.HasExited) {
  $proc.Kill()
  throw 'window did not close cleanly'
}
Write-Output 'window closed'

Start-Sleep -Seconds 1
try {
  $h = Invoke-WebRequest -Uri 'http://127.0.0.1:8765/health' -UseBasicParsing -TimeoutSec 2
  Write-Output ('UNEXPECTED service still up: ' + $h.Content)
} catch {
  Write-Output 'service is down after close'
}
Get-Process uvoice,asr_stream_server,uVoiceApp -ErrorAction SilentlyContinue | ForEach-Object { Write-Output ("leftover " + $_.Name + " " + $_.Id) }

$desk = Get-ChildItem ([Environment]::GetFolderPath('Desktop')) -Filter '*Voice*' | ForEach-Object { $_.Name }
Write-Output ('desktop: ' + ($desk -join ', '))
Write-Output 'TEST OK'
