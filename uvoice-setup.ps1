$ErrorActionPreference = 'Stop'
$root = (Split-Path -Parent $MyInvocation.MyCommand.Path)
$log  = Join-Path $root 'setup-log.txt'

function Log {
    param([string]$Message)
    $line = '[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss zzz'), $Message
    Add-Content -Path $log -Value $line -Encoding UTF8
    Write-Output $line
}

function Download-File {
    param(
        [string]$Url,
        [string]$OutFile,
        [long]$MinBytes = 1
    )
    if ((Test-Path $OutFile) -and ((Get-Item $OutFile).Length -ge $MinBytes)) {
        Log ("Already have {0} ({1} bytes)" -f $OutFile, (Get-Item $OutFile).Length)
        return
    }
    $tmp = "$OutFile.partial"
    Log "Downloading $Url"
    cmd.exe /c "curl.exe -L --fail --retry 5 --retry-all-errors -C - --output `"$tmp`" $Url"
    if ($LASTEXITCODE -ne 0) { throw "curl failed for $Url (exit $LASTEXITCODE)" }
    $len = (Get-Item $tmp).Length
    if ($len -lt $MinBytes) { throw "Downloaded $OutFile is only $len bytes, expected at least $MinBytes" }
    Move-Item -Path $tmp -Destination $OutFile -Force
    Log ("Saved {0} ({1} bytes)" -f $OutFile, $len)
}

New-Item -ItemType Directory -Force -Path $root, "$root\tools", "$root\models", "$root\samples", "$root\src", "$root\logs", "$root\staging" | Out-Null
if (-not (Test-Path $log)) { New-Item -ItemType File -Path $log | Out-Null }

Log '=== uVoice setup start ==='
Log ("Host={0} User={1}" -f $env:COMPUTERNAME, $env:USERNAME)

$expectedToolchainHash = '54c2bb9962e8a30c8270e34c5efc3d5fee579f53087fa7d435b95fbba2af7b2b'
$sfx  = Join-Path $root 'w64devkit-x64-2.11.0.7z.exe'
$gcc  = Join-Path $root 'tools\w64devkit\bin\gcc.exe'
$srcDir = Join-Path $root 'src\VibeASR.cpp'
$asrExe = Join-Path $srcDir 'build\bin\asr_infer.exe'
$vae = Join-Path $root 'models\vibeasr-vae-encoder-i8_s.gguf'
$lm  = Join-Path $root 'models\vibeasr-lm-i2_s-embed-q6_k.gguf'
$sample = Join-Path $root 'samples\jfk.wav'
$wavIn  = Join-Path $root 'jfk.wav'

# Pinned to the official microsoft/VibeASR.cpp main commit checked today
$vibeSha = 'c4334009c88060f86cdbbd684b62662f710b6c20'
$llamaSha = 'a2fdadc20285df2dce90402fca9264a93a8eb32f'

if (Test-Path $wavIn) {
    Copy-Item -Path $wavIn -Destination $sample -Force
    Log "Copied test WAV to $sample"
} elseif (-not (Test-Path $sample)) {
    throw "Missing test WAV: $wavIn"
}

# --- portable MinGW toolchain (not Visual Studio; stays inside uVoice) ---
if (-not (Test-Path $sfx)) {
    Download-File -Url 'https://github.com/skeeto/w64devkit/releases/download/v2.11.0/w64devkit-x64-2.11.0.7z.exe' -OutFile $sfx -MinBytes 60000000
}
$hash = (Get-FileHash -Path $sfx -Algorithm SHA256).Hash.ToLower()
Log "Toolchain SHA256=$hash"
if ($hash -ne $expectedToolchainHash) { throw "Toolchain hash mismatch" }

if (Test-Path $gcc) {
    Log 'Toolchain already extracted.'
} else {
    Unblock-File -Path $sfx
    Log 'Extracting w64devkit into tools\ ...'
    $p = Start-Process -FilePath $sfx -ArgumentList @('-y', "-o$root\tools") -WorkingDirectory "$root\tools" -Wait -PassThru -NoNewWindow
    Log ("Extractor exit code: {0}" -f $p.ExitCode)
    if (-not (Test-Path $gcc)) {
        $found = Get-ChildItem -Path $root -Recurse -Filter gcc.exe -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($found) { Log ("gcc found at {0}" -f $found.FullName) }
        throw 'gcc.exe not found after extract'
    }
    Log 'Toolchain extracted.'
}

# --- official VibeASR.cpp source plus the pinned llama.cpp submodule ---
if (Test-Path (Join-Path $srcDir 'CMakeLists.txt')) {
    Log 'Source already extracted.'
} else {
    $vibeTar = Join-Path $root "staging\VibeASR.cpp-$vibeSha.tar.gz"
    $llamaTar = Join-Path $root "staging\llama.cpp-$llamaSha.tar.gz"
    Download-File -Url "https://github.com/microsoft/VibeASR.cpp/archive/$vibeSha.tar.gz" -OutFile $vibeTar -MinBytes 10000
    Download-File -Url "https://github.com/XsquirrelC/llama.cpp/archive/$llamaSha.tar.gz" -OutFile $llamaTar -MinBytes 1000000
    Log 'Extracting official source archives...'
    & tar.exe -xf $vibeTar -C (Join-Path $root 'staging')
    & tar.exe -xf $llamaTar -C (Join-Path $root 'staging')
    $vibeExtracted = Join-Path $root "staging\VibeASR.cpp-$vibeSha"
    $llamaExtracted = Join-Path $root "staging\llama.cpp-$llamaSha"
    if (-not (Test-Path (Join-Path $vibeExtracted 'CMakeLists.txt'))) { throw 'VibeASR.cpp extract failed' }
    if (-not (Test-Path (Join-Path $llamaExtracted 'CMakeLists.txt'))) { throw 'llama.cpp extract failed' }
    New-Item -ItemType Directory -Force -Path (Join-Path $root 'src') | Out-Null
    Move-Item -Path $vibeExtracted -Destination $srcDir
    $llamaDest = Join-Path $srcDir '3rdparty\llama.cpp'
    if (Test-Path $llamaDest) { Remove-Item -Path $llamaDest -Recurse -Force }
    Move-Item -Path $llamaExtracted -Destination $llamaDest
    Log 'Source extracted.'
}

# Session PATH only; do not change system/user PATH
$toolBin = Join-Path $root 'tools\w64devkit\bin'
$env:PATH = "$toolBin;$env:PATH"
$env:CC = 'gcc'
$env:CXX = 'g++'

Log ('gcc: ' + (& gcc.exe --version | Select-Object -First 1))
Log ('cmake: ' + (& cmake.exe --version | Select-Object -First 1))
Log ('ninja: ' + (& ninja.exe --version | Select-Object -First 1))

# --- build asr_infer only ---
if (Test-Path $asrExe) {
    Log 'asr_infer.exe already built.'
} else {
    Log 'Configuring CMake (Ninja, Release, gcc)...'
    Set-Location $srcDir
    $cfgLog = Join-Path $root 'logs\cmake-configure.txt'
    $bldLog = Join-Path $root 'logs\cmake-build.txt'
    $cfgCmd = "cmake.exe -B build -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_C_COMPILER=gcc -DCMAKE_CXX_COMPILER=g++ > `"$cfgLog`" 2>&1"
    cmd.exe /c $cfgCmd
    if ($LASTEXITCODE -ne 0) {
        Log (Get-Content $cfgLog -Raw)
        throw "CMake configure failed, see $cfgLog"
    }
    Log 'CMake configure OK. Building asr_infer...'
    $bldCmd = "cmake.exe --build build --target asr_infer -j 4 > `"$bldLog`" 2>&1"
    cmd.exe /c $bldCmd
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $asrExe)) {
        Log (Get-Content $bldLog -Raw)
        throw "Build failed, see $bldLog"
    }
    Log 'Build OK.'
}

# Official Hugging Face GGUF files only (skip the 10.7 GB SafeTensors)
Download-File -Url 'https://huggingface.co/microsoft/VibeVoice-ASR-BitNet/resolve/main/vibeasr-vae-encoder-i8_s.gguf?download=true' -OutFile $vae -MinBytes 500000000
Download-File -Url 'https://huggingface.co/microsoft/VibeVoice-ASR-BitNet/resolve/main/vibeasr-lm-i2_s-embed-q6_k.gguf?download=true' -OutFile $lm -MinBytes 800000000

Log 'Running asr_infer on samples\jfk.wav (4 threads, greedy)...'
$testLog = Join-Path $root 'logs\asr-test.txt'
Set-Location $srcDir
$inferArgs = @(
    '--vae-model', $vae,
    '--lm-model', $lm,
    '--audio', $sample,
    '-t', '4',
    '--greedy'
)
$sw = [System.Diagnostics.Stopwatch]::StartNew()
$argLine = ($inferArgs | ForEach-Object { if ($_ -match '\s') { '"{0}"' -f $_ } else { $_ } }) -join ' '
cmd.exe /c "`"$asrExe`" $argLine > `"$testLog`" 2>&1"
$code = $LASTEXITCODE
$sw.Stop()
Log ("asr_infer exit=$code wall_ms={0}" -f $sw.ElapsedMilliseconds)
Log '=== asr_infer output follows ==='
Get-Content $testLog | ForEach-Object { Log $_ }
Log '=== uVoice setup done ==='
if ($code -ne 0) { exit $code }
exit 0
