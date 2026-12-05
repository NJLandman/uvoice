$ErrorActionPreference = 'Continue'
$root = (Split-Path -Parent $MyInvocation.MyCommand.Path)
$toolBin = Join-Path $root 'tools\w64devkit\bin'
$env:PATH = "$toolBin;$env:PATH"
$env:CC = 'gcc'
$env:CXX = 'g++'
$log = Join-Path $root 'logs\build-uvoice.txt'
New-Item -ItemType Directory -Force -Path (Join-Path $root 'logs'), (Join-Path $root 'tmp'), (Join-Path $root 'samples'), (Join-Path $root 'src-uvoice') | Out-Null

function Log($m) {
    $line = '[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss zzz'), $m
    Add-Content -Path $log -Value $line
    Write-Output $line
}

Log '=== build asr_stream_server if needed ==='
$serverExe = Join-Path $root 'src\VibeASR.cpp\build\bin\asr_stream_server.exe'
if (-not (Test-Path $serverExe)) {
    $srcDir = Join-Path $root 'src\VibeASR.cpp'
    $bldLog = Join-Path $root 'logs\cmake-build-server.txt'
    cmd.exe /c "cd /d `"$srcDir`" && cmake.exe --build build --target asr_stream_server -j 4 > `"$bldLog`" 2>&1"
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $serverExe)) {
        Log (Get-Content $bldLog -Raw)
        throw "asr_stream_server build failed, see $bldLog"
    }
    Log 'asr_stream_server built.'
} else {
    Log 'asr_stream_server already present.'
}

Log '=== compile uvoice.exe ==='
$cpp = Join-Path $root 'src-uvoice\uvoice.cpp'
$exe = Join-Path $root 'uvoice.exe'
$cxxLog = Join-Path $root 'logs\g++-uvoice.txt'
cmd.exe /c "g++.exe -O2 -std=c++17 -static -o `"$exe`" `"$cpp`" -lws2_32 -ladvapi32 > `"$cxxLog`" 2>&1"
if ($LASTEXITCODE -ne 0 -or -not (Test-Path $exe)) {
    Log (Get-Content $cxxLog -Raw)
    throw "uvoice.exe compile failed, see $cxxLog"
}
Log ('uvoice.exe compiled, bytes=' + (Get-Item $exe).Length)

Log '=== second sample via Windows speech ==='
$sample2 = Join-Path $root 'samples\uvoice-hello.wav'
Add-Type -AssemblyName System.Speech
$synth = New-Object System.Speech.Synthesis.SpeechSynthesizer
$synth.Rate = -2
$synth.SetOutputToWaveFile($sample2)
$synth.Speak('uVoice is a local speech to text service.')
$synth.Dispose()
Log ('wrote ' + $sample2 + ' bytes=' + (Get-Item $sample2).Length)

Log '=== start uVoice ==='
# Make sure a previous instance is gone
cmd.exe /c "`"$root\stop-uvoice.bat`""
Start-Sleep -Seconds 1
cmd.exe /c "`"$root\start-uvoice.bat`""

$health = $null
for ($i = 0; $i -lt 90; $i++) {
    try {
        $health = Invoke-WebRequest -Uri 'http://127.0.0.1:8765/health' -UseBasicParsing -TimeoutSec 2
        if ($health.StatusCode -eq 200 -and $health.Content -match 'ok') { break }
    } catch { }
    Start-Sleep -Seconds 1
    $health = $null
}
if (-not $health) { throw 'uVoice did not become healthy in time' }
Log ('health: ' + $health.StatusCode + ' ' + $health.Content)

function Post-Wav($path, $label) {
    $bytes = [System.IO.File]::ReadAllBytes($path)
    $resp = Invoke-WebRequest -Uri 'http://127.0.0.1:8765/transcribe' -Method Post -ContentType 'audio/wav' -Body $bytes -UseBasicParsing -TimeoutSec 180
    Log ("POST {0} status={1} body={2}" -f $label, $resp.StatusCode, $resp.Content)
    return $resp
}

$jfk = Post-Wav (Join-Path $root 'samples\jfk.wav') 'jfk'
$hello = Post-Wav $sample2 'uvoice-hello'

Log '=== bind check ==='
$net = cmd.exe /c "netstat -ano -p TCP | findstr :8765"
Log ('netstat: ' + (($net | Out-String).Trim()))

$lan = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
    Where-Object { $_.IPAddress -ne '127.0.0.1' -and $_.PrefixOrigin -ne 'WellKnown' } |
    Select-Object -ExpandProperty IPAddress -Unique
Log ('lan addresses: ' + (($lan | Out-String).Trim()))
$remoteFail = @()
foreach ($ip in $lan) {
    try {
        $r = Invoke-WebRequest -Uri ("http://{0}:8765/health" -f $ip) -UseBasicParsing -TimeoutSec 3
        Log ("UNEXPECTED success on {0}: {1} {2}" -f $ip, $r.StatusCode, $r.Content)
        $remoteFail += "UNEXPECTED:$ip"
    } catch {
        Log ("non-localhost $ip failed as expected: " + $_.Exception.Message)
        $remoteFail += "FAIL_OK:$ip"
    }
}

# also a garbage POST should be rejected
try {
    $bad = [System.Text.Encoding]::ASCII.GetBytes('this is not audio')
    $br = Invoke-WebRequest -Uri 'http://127.0.0.1:8765/transcribe' -Method Post -ContentType 'text/plain' -Body $bad -UseBasicParsing -TimeoutSec 10
    Log ("UNEXPECTED accepted non-audio: " + $br.StatusCode + ' ' + $br.Content)
} catch {
    Log ('non-audio rejected as expected: ' + $_.Exception.Message)
}

Log '=== stop uVoice ==='
cmd.exe /c "`"$root\stop-uvoice.bat`""
Start-Sleep -Seconds 2
$stopped = $false
try {
    $h2 = Invoke-WebRequest -Uri 'http://127.0.0.1:8765/health' -UseBasicParsing -TimeoutSec 2
    Log ('UNEXPECTED still running: ' + $h2.Content)
} catch {
    Log 'health after stop failed as expected (service is down).'
    $stopped = $true
}

# leftover temp files?
$leftover = @(Get-ChildItem (Join-Path $root 'tmp') -ErrorAction SilentlyContinue)
Log ('tmp leftovers: ' + $leftover.Count)

Log '=== test done ==='
