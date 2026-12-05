$ErrorActionPreference = 'Stop'
$desk = ([Environment]::GetFolderPath('Desktop'))
$exe = (Join-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) 'uVoiceApp.exe')
$ico = (Join-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) 'uVoice.ico')
if (-not (Test-Path $exe)) { throw 'uVoiceApp.exe missing' }
if (-not (Test-Path $ico)) { throw 'uVoice.ico missing' }

$sh = New-Object -ComObject WScript.Shell
$newPath = Join-Path $desk 'uVoice.lnk'
$lnk = $sh.CreateShortcut($newPath)
$lnk.TargetPath = $exe
$lnk.WorkingDirectory = (Split-Path -Parent $MyInvocation.MyCommand.Path)
$lnk.IconLocation = $ico
$lnk.Description = 'uVoice'
$lnk.Save()
Write-Output "created $newPath -> $exe"

$old1 = Join-Path $desk 'Start uVoice.lnk'
$old2 = Join-Path $desk 'Stop uVoice.lnk'
foreach ($p in @($old1, $old2)) {
  if (Test-Path $p) {
    Remove-Item $p -Force
    Write-Output "deleted $p"
  } else {
    Write-Output "already gone $p"
  }
}

# confirm
Get-ChildItem $desk -Filter '*Voice*' | ForEach-Object { $_.Name }
$check = $sh.CreateShortcut($newPath)
Write-Output ("target={0}" -f $check.TargetPath)
Write-Output ("icon={0}" -f $check.IconLocation)
# make sure we did not enable login
$startup = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Startup\uVoice.bat'
Write-Output ("login-script={0}" -f (Test-Path $startup))
