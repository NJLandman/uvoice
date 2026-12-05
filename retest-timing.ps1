$ErrorActionPreference = 'Stop'
$root = (Split-Path -Parent $MyInvocation.MyCommand.Path)
$toolBin = Join-Path $root 'tools\w64devkit\bin'
$env:PATH = "$toolBin;$env:PATH"
$cpp = Join-Path $root 'src-uvoice\uvoice.cpp'
$exe = Join-Path $root 'uvoice.exe'
$cxxLog = Join-Path $root 'logs\g++-uvoice.txt'
cmd.exe /c "g++.exe -O2 -std=c++17 -static -o `"$exe`" `"$cpp`" -lws2_32 -ladvapi32 > `"$cxxLog`" 2>&1"
if ($LASTEXITCODE -ne 0) { Get-Content $cxxLog; throw 'compile failed' }
Write-Output 'compiled ok'
cmd.exe /c "`"$root\stop-uvoice.bat`""
Start-Sleep -Seconds 1
cmd.exe /c "`"$root\start-uvoice.bat`""
$ok = $false
for ($i = 0; $i -lt 90; $i++) {
    try {
        $h = Invoke-WebRequest -Uri 'http://127.0.0.1:8765/health' -UseBasicParsing -TimeoutSec 2
        if ($h.StatusCode -eq 200 -and $h.Content -match 'ok') { $ok = $true; break }
    } catch {}
    Start-Sleep -Seconds 1
}
if (-not $ok) { throw 'not healthy' }
function Post-Wav($path, $label) {
    $bytes = [System.IO.File]::ReadAllBytes($path)
    $resp = Invoke-WebRequest -Uri 'http://127.0.0.1:8765/transcribe' -Method Post -ContentType 'audio/wav' -Body $bytes -UseBasicParsing -TimeoutSec 180
    Write-Output ("POST {0} {1}" -f $label, $resp.Content)
}
Post-Wav (Join-Path $root 'samples\jfk.wav') 'jfk'
Post-Wav (Join-Path $root 'samples\uvoice-hello.wav') 'hello'
cmd.exe /c "`"$root\stop-uvoice.bat`""
Start-Sleep -Seconds 2
try {
    Invoke-WebRequest -Uri 'http://127.0.0.1:8765/health' -UseBasicParsing -TimeoutSec 2 | Out-Null
    Write-Output 'UNEXPECTED still up'
} catch { Write-Output 'stopped ok' }
