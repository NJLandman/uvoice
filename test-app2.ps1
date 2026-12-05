$ErrorActionPreference = 'Stop'
$root = (Split-Path -Parent $MyInvocation.MyCommand.Path)
$exe = Join-Path $root 'uVoiceApp.exe'
$jfk = Join-Path $root 'samples\jfk.wav'
$shot = Join-Path $root 'logs\uvoice-app.png'
New-Item -ItemType Directory -Force -Path (Join-Path $root 'logs') | Out-Null

Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
Add-Type -AssemblyName System.Drawing

Add-Type -ReferencedAssemblies System.Drawing,System.Windows.Forms -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
using System.Text;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Imaging;
public static class UVoiceCap {
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT r);
  [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hWnd, IntPtr hdcBlt, uint nFlags);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint uFlags);
  [DllImport("user32.dll")] public static extern IntPtr SendMessage(IntPtr hWnd, int msg, IntPtr wParam, IntPtr lParam);
  [DllImport("user32.dll", CharSet=CharSet.Unicode, EntryPoint="SendMessage")]
  public static extern int SendMessageBuf(IntPtr hWnd, int msg, int wParam, StringBuilder lParam);
  [DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr h, EnumProc cb, IntPtr l);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }
  public const uint SWP_NOZORDER = 0x0004;
  public const uint SWP_SHOWWINDOW = 0x0040;
  public static List<IntPtr> FindEdits(IntPtr parent) {
    var list = new List<IntPtr>();
    EnumProc cb = (h, l) => {
      var sb = new StringBuilder(256);
      GetClassName(h, sb, 256);
      if (sb.ToString().IndexOf("EDIT") >= 0) list.Add(h);
      return true;
    };
    EnumChildWindows(parent, cb, IntPtr.Zero);
    return list;
  }
  public static string GetEditText(IntPtr h) {
    int len = SendMessage(h, 0x000E, IntPtr.Zero, IntPtr.Zero).ToInt32();
    if (len <= 0) return "";
    var sb = new StringBuilder(len + 1);
    SendMessageBuf(h, 0x000D, sb.Capacity, sb);
    return sb.ToString();
  }
  public static void ClickHwnd(IntPtr h) { SendMessage(h, 0x00F5, IntPtr.Zero, IntPtr.Zero); }
  public static void Capture(IntPtr hwnd, string path) {
    RECT r;
    GetWindowRect(hwnd, out r);
    int w = r.Right - r.Left;
    int h = r.Bottom - r.Top;
    if (w < 10 || h < 10) throw new Exception("bad window size " + w + "x" + h);
    using (var bmp = new Bitmap(w, h))
    using (var g = Graphics.FromImage(bmp)) {
      IntPtr hdc = g.GetHdc();
      bool ok = PrintWindow(hwnd, hdc, 2);
      g.ReleaseHdc(hdc);
      if (!ok || IsMostlyBlank(bmp)) {
        g.CopyFromScreen(r.Left, r.Top, 0, 0, bmp.Size);
      }
      bmp.Save(path, ImageFormat.Png);
    }
  }
  static bool IsMostlyBlank(Bitmap bmp) {
    int sample = 0, ink = 0;
    for (int y = 10; y < bmp.Height - 10; y += 8)
      for (int x = 10; x < bmp.Width - 10; x += 8) {
        sample++;
        Color c = bmp.GetPixel(x, y);
        if (c.R < 250 || c.G < 250 || c.B < 250) ink++;
      }
    return sample > 0 && ink < sample / 20;
  }
}
"@

function Get-ByName($win, $name) {
  $c = New-Object System.Windows.Automation.PropertyCondition(
    [System.Windows.Automation.AutomationElement]::NameProperty, $name)
  return $win.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $c)
}
function Get-Win($proc) {
  $proc.Refresh()
  if ($proc.MainWindowHandle -eq [IntPtr]::Zero) { return $null }
  return [System.Windows.Automation.AutomationElement]::FromHandle($proc.MainWindowHandle)
}
function Get-Status($win) {
  foreach ($n in @('Running','Loading','Stopped')) {
    if (Get-ByName $win $n) { return $n }
  }
  return ''
}
function Click-Name($win, $name) {
  $el = Get-ByName $win $name
  if (-not $el) { throw "control not found: $name" }
  $hwnd = [IntPtr]$el.Current.NativeWindowHandle
  if ($hwnd -eq [IntPtr]::Zero) { throw "no hwnd for $name" }
  [UVoiceCap]::ClickHwnd($hwnd)
  Write-Output "clicked $name"
}

cmd.exe /c "`"$root\stop-uvoice.bat`"" | Out-Null
Get-Process uVoiceApp -ErrorAction SilentlyContinue | Stop-Process -Force
Start-Sleep -Seconds 1

Write-Output 'launching'
$proc = Start-Process -FilePath $exe -WorkingDirectory $root -ArgumentList @('--file', $jfk) -PassThru
$win = $null
for ($i = 0; $i -lt 30; $i++) { Start-Sleep -Milliseconds 400; $win = Get-Win $proc; if ($win) { break } }
if (-not $win) { throw 'window did not open' }
Write-Output 'window opened'

[UVoiceCap]::ShowWindow($proc.MainWindowHandle, 9) | Out-Null
# Place on screen and give it a definite physical size
[UVoiceCap]::SetWindowPos($proc.MainWindowHandle, [IntPtr]::Zero, 60, 40, 640, 720, 0x0004 -bor 0x0040) | Out-Null
[UVoiceCap]::SetForegroundWindow($proc.MainWindowHandle) | Out-Null
Start-Sleep -Milliseconds 500

$win = Get-Win $proc
Write-Output ('initial status: ' + (Get-Status $win))
Click-Name $win 'Start'

$ready = $false
for ($i = 0; $i -lt 90; $i++) {
  Start-Sleep -Seconds 1
  $win = Get-Win $proc
  $st = Get-Status $win
  Write-Output ("status $i $st")
  if ($st -eq 'Running') { $ready = $true; break }
}
if (-not $ready) { throw 'status did not turn Running' }

$win = Get-Win $proc
Click-Name $win 'Transcribe'

$timing = ''
$transcript = ''
for ($i = 0; $i -lt 60; $i++) {
  Start-Sleep -Seconds 1
  $win = Get-Win $proc
  $all = $win.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
  foreach ($el in $all) { if ($el.Current.Name -like 'Took*') { $timing = $el.Current.Name; break } }
  $edits = [UVoiceCap]::FindEdits($proc.MainWindowHandle)
  if ($edits.Count -ge 2) { $transcript = [UVoiceCap]::GetEditText($edits[1]) }
  if ($timing -or ($transcript -and $transcript.Length -gt 10)) { break }
  Write-Output ("wait $i timing='$timing' len=" + $(if ($transcript) { $transcript.Length } else { 0 }))
}
if (-not $timing -and -not $transcript) { throw 'transcribe did not finish' }
Write-Output ('transcript: ' + $transcript)
Write-Output ('timing: ' + $timing)

[UVoiceCap]::SetForegroundWindow($proc.MainWindowHandle) | Out-Null
Start-Sleep -Milliseconds 500
[UVoiceCap]::Capture($proc.MainWindowHandle, $shot)
Write-Output ("screenshot $shot bytes=" + (Get-Item $shot).Length)

$win = Get-Win $proc
Click-Name $win 'Stop'
for ($i = 0; $i -lt 15; $i++) {
  Start-Sleep -Milliseconds 400
  if ((Get-Status (Get-Win $proc)) -eq 'Stopped') { break }
}
Write-Output ('status after stop: ' + (Get-Status (Get-Win $proc)))

$proc.CloseMainWindow() | Out-Null
$proc.WaitForExit(8000) | Out-Null
if (-not $proc.HasExited) { $proc.Kill(); throw 'window did not close cleanly' }
Write-Output 'window closed'
Start-Sleep -Seconds 1
try {
  Invoke-WebRequest -Uri 'http://127.0.0.1:8765/health' -UseBasicParsing -TimeoutSec 2 | Out-Null
  Write-Output 'UNEXPECTED service still up'
  cmd.exe /c "`"$root\stop-uvoice.bat`"" | Out-Null
} catch { Write-Output 'service is down' }
$desk = @(Get-ChildItem ([Environment]::GetFolderPath('Desktop')) -Filter '*Voice*' | ForEach-Object { $_.Name })
Write-Output ('desktop: ' + ($desk -join ', '))
Write-Output 'TEST OK'
