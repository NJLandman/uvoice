$ErrorActionPreference = 'Stop'
$root = (Split-Path -Parent $MyInvocation.MyCommand.Path)
$csc = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$cs = Join-Path $root 'src-uvoice\uVoiceApp.cs'
$ico = Join-Path $root 'uVoice.ico'
$man = Join-Path $root 'src-uvoice\uVoice.manifest'
$out = Join-Path $root 'uVoiceApp.exe'
if (-not (Test-Path $csc)) { throw 'csc.exe not found' }
$args = @(
  '/nologo', '/optimize+', '/target:winexe',
  "/win32icon:$ico",
  "/win32manifest:$man",
  "/out:$out",
  '/r:System.Windows.Forms.dll',
  '/r:System.Drawing.dll',
  $cs
)
& $csc @args
if ($LASTEXITCODE -ne 0 -or -not (Test-Path $out)) { throw 'compile failed' }
Write-Output ("compiled {0} bytes={1}" -f $out, (Get-Item $out).Length)
