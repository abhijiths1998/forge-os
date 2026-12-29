# What .gitlab/ci/etch.yml runs on GitLab's Windows machine: builds Etch, puts
# everything it needs beside it except the speech model (~550 MB, which the app
# downloads the first time), tries it, and leaves the installer and the
# portable .zip in dist\. Works in Windows PowerShell 5.1 and in PowerShell 7.
#   etch.exe                         the app (Flutter)
#   etch-rec.exe                     the engine (lib/engine.dart, compiled)
#   tools\fn-capture.exe             speakers/microphone capture
#   tools\fn-captions.exe            Teams live captions with speaker names
#   tools\ffmpeg.exe, ffprobe.exe
#   tools\whisper\                   whisper.cpp with Vulkan (any GPU) + CPU
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'  # downloads are many times slower with it
[Net.ServicePointManager]::SecurityProtocol = 'Tls12'
$root = $env:CI_PROJECT_DIR
$tmp = "$root\tmp"
New-Item -ItemType Directory -Force $tmp, "$root\dist", "$root\screenshots" | Out-Null

function Step($name) { Write-Host "==> $name  ($(Get-Date -Format HH:mm:ss))" }
function Get-File($url, $to) { Invoke-WebRequest -UseBasicParsing $url -OutFile $to }
# Programs do not stop a script when they fail.
# ($rest stays a list: a lone argument would be passed letter by letter.)
function Run { $cmd = $args[0]; $rest = @($args | Select-Object -Skip 1); & $cmd @rest; if ($LASTEXITCODE) { throw "$cmd $rest exited with $LASTEXITCODE" } }
function Save-Screen($to) {
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
    $bmp = New-Object System.Drawing.Bitmap $b.Width, $b.Height
    [System.Drawing.Graphics]::FromImage($bmp).CopyFromScreen($b.Location, [System.Drawing.Point]::Empty, $b.Size)
    $bmp.Save($to)
}

Step "Flutter $env:FLUTTER_VERSION"
$zip = "$tmp\flutter.zip"
Get-File "https://storage.googleapis.com/flutter_infra_release/releases/stable/windows/flutter_windows_$env:FLUTTER_VERSION-stable.zip" $zip
if ((Get-FileHash $zip -Algorithm SHA256).Hash -ne $env:FLUTTER_SHA256) { throw 'the Flutter download is not the pinned one' }
Run tar -xf $zip -C C:\
Remove-Item $zip
$env:PATH = "C:\flutter\bin;$env:PATH"
git config --global --add safe.directory '*'
Run flutter --disable-analytics

Step 'Test and build the app'
Set-Location "$root\apps\etch"
Run flutter pub get
Run flutter test
Run flutter build windows --release
$rel = "$root\apps\etch\build\windows\x64\runner\Release"
Run dart compile exe bin/etch_rec.dart -o "$rel\etch-rec.exe"

# whisper.cpp with Vulkan, so transcription uses any GPU (NVIDIA, AMD, Intel).
# Backends load at run time: without a Vulkan driver it uses the CPU.
if (!(Test-Path "$root\whisper-dist\ggml-vulkan.dll")) {
    Step 'Vulkan SDK'
    Get-File 'https://sdk.lunarg.com/sdk/download/latest/windows/vulkan_sdk.exe' "$tmp\vulkan.exe"
    $p = Start-Process "$tmp\vulkan.exe" -ArgumentList '--root C:\VulkanSDK --accept-licenses --default-answer --confirm-command install' -Wait -PassThru
    if ($p.ExitCode) { throw "the Vulkan SDK's installer exited with $($p.ExitCode)" }
    $env:VULKAN_SDK = 'C:\VulkanSDK'
    $env:PATH = "C:\VulkanSDK\Bin;$env:PATH"

    Step 'whisper.cpp'
    Set-Location $tmp
    Run git clone -q --depth 1 --branch $env:WHISPER_VERSION https://github.com/ggml-org/whisper.cpp whisper-src
    # fn-transcribe (mixed languages) builds as one of whisper.cpp's examples.
    Copy-Item -Recurse "$root\apps\etch\windows\transcribe" whisper-src\examples\fn-transcribe
    Add-Content whisper-src\examples\CMakeLists.txt "`nadd_subdirectory(fn-transcribe)"
    Run cmake -S whisper-src -B whisper-build -DGGML_VULKAN=ON -DGGML_BACKEND_DL=ON -DGGML_CPU_ALL_VARIANTS=ON `
        -DGGML_NATIVE=OFF -DBUILD_SHARED_LIBS=ON -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_EXAMPLES=ON -DWHISPER_SDL2=OFF
    Run cmake --build whisper-build --config Release --target whisper-cli fn-transcribe --parallel
    New-Item -ItemType Directory -Force "$root\whisper-dist" | Out-Null
    foreach ($exe in 'whisper-cli.exe', 'fn-transcribe.exe') {
        $bin = Get-ChildItem -Recurse whisper-build -Filter $exe | Select-Object -First 1
        if (!$bin) { throw "$exe was not built" }
        Copy-Item $bin.FullName "$root\whisper-dist\"
    }
    Get-ChildItem -Recurse whisper-build -Filter *.dll | Where-Object FullName -match '\\Release\\' | Copy-Item -Destination "$root\whisper-dist\"
    if (!(Test-Path "$root\whisper-dist\ggml-vulkan.dll")) { throw 'ggml-vulkan.dll was not built' }
}

Step 'ffmpeg and whisper beside the app'
Get-File "https://github.com/GyanD/codexffmpeg/releases/download/$env:FFMPEG_VERSION/ffmpeg-$env:FFMPEG_VERSION-essentials_build.zip" "$tmp\ffmpeg.zip"
Expand-Archive "$tmp\ffmpeg.zip" "$tmp\ffmpeg"
$ffbin = (Get-ChildItem -Recurse "$tmp\ffmpeg" -Filter ffmpeg.exe | Select-Object -First 1).DirectoryName
New-Item -ItemType Directory -Force "$rel\tools\whisper" | Out-Null
Copy-Item "$ffbin\ffmpeg.exe", "$ffbin\ffprobe.exe" "$rel\tools\"
Copy-Item "$root\whisper-dist\*" "$rel\tools\whisper\"

# The engine end to end, without a microphone or speakers.
Step 'Try it: a speech sample with a tiny model'
$t = "$tmp\fn-test"
New-Item -ItemType Directory -Force "$t\notes\A note", "$t\notes\Mixed", "$env:APPDATA\Etch" | Out-Null
'# A note' | Set-Content "$t\notes\A note\note.md"
'# Mixed' | Set-Content "$t\notes\Mixed\note.md"
'ai=none' | Set-Content "$env:APPDATA\Etch\config"
Get-File https://github.com/ggml-org/whisper.cpp/raw/master/samples/jfk.wav "$t\jfk.wav"
Get-File https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-tiny.en.bin "$t\tiny.bin"
Get-File https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-tiny.bin "$t\tiny-multi.bin"
$env:FORGE_NOTES_DIR = "$t\notes"
$env:FORGE_NOTES_MODEL = "$t\tiny.bin"
& "$rel\etch-rec.exe" doctor
# What local AI model this machine gets (no Claude Code here).
$ai = & "$rel\etch-rec.exe" local-ai
$ai
if (-not ($ai -match '^ram_mb=[1-9]') -or -not ($ai -match '^recommended=qwen3')) { throw "local-ai didn't detect the memory" }
Run "$rel\etch-rec.exe" import "$t\notes\A note" "$t\jfk.wav" --lang en
$txt = Get-Content (Get-ChildItem -Recurse "$t\notes\A note" -Filter transcript.txt | Select-Object -First 1).FullName -Raw
"transcript: $txt"
if ($txt -notmatch 'country') { throw 'unexpected transcript' }

# fn-transcribe picks each stretch's language among English and Malayalam (the
# sample is English); no Malayalam model is downloaded here.
Step 'Try it: mixed languages'
if (!(Test-Path "$rel\tools\whisper\fn-transcribe.exe")) { throw 'fn-transcribe.exe is missing' }
$env:FORGE_NOTES_MODEL = "$t\tiny-multi.bin"
Run "$rel\etch-rec.exe" import "$t\notes\Mixed" "$t\jfk.wav" --langs 'en,ml'
$rec = (Get-ChildItem "$t\notes\Mixed\recordings" | Select-Object -First 1).FullName
$meta = Get-Content "$rec\meta" -Raw
$txt = Get-Content "$rec\transcript.txt" -Raw
if ($meta -notmatch 'transcript=mixed' -or $meta -notmatch 'langs_heard=en') { throw 'not transcribed as mixed, or English not detected' }
if ($txt -notmatch 'country') { throw 'unexpected transcript of the mixed sample' }

# The helper runs (no Teams here, so no panel), and the engine turns a captions
# file into a transcript with speaker names.
Step 'Try it: Teams captions'
foreach ($f in 'fn-captions.exe', 'fn-ocr.ps1', 'fn-region.ps1') { if (!(Test-Path "$rel\tools\$f")) { throw "$f was not installed" } }
Run "$rel\tools\fn-captions.exe" --dump "$tmp\teams-dump.txt"
$r = "$t\notes\A note\recordings\teams"
New-Item -ItemType Directory -Force $r | Out-Null
Copy-Item "$t\jfk.wav" "$r\audio.opus"
"mode=audio`nlang=en`nstarted_ms=1700000000000`nended_ms=1700000100000" | Set-Content "$r\meta"
'{"id":"1","t":1700000002000,"u":0,"speaker":"Asha Rao","text":"We ship on Friday."}' | Set-Content "$r\captions.jsonl"
Run "$rel\etch-rec.exe" process $r
$txt = Get-Content "$r\transcript.txt" -Raw
"transcript: $txt"
if ($txt -notmatch 'Asha Rao: We ship on Friday') { throw 'captions were not used' }

# There may be no screen to take a picture of: that fails nothing.
Step 'Picture of the app'
try {
    $p = Start-Process "$rel\etch.exe" -PassThru
    Start-Sleep 20
    if ($p.HasExited) { Write-Warning "the app exited with $($p.ExitCode)" } else { Save-Screen "$root\screenshots\etch.png"; Stop-Process -Id $p.Id }
} catch { Write-Warning "no picture: $_" }

Step 'Package'
Set-Location "$root\apps\etch"
$ver = (Select-String -Path pubspec.yaml -Pattern '^version:\s*([^+\s]+)').Matches[0].Groups[1].Value
Compress-Archive -Path "$rel\*" -DestinationPath "$root\dist\Etch-$ver-windows-x64-portable.zip"
function Find-Iscc {
    "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe", "$env:ProgramFiles\Inno Setup 6\ISCC.exe" | Where-Object { Test-Path $_ } | Select-Object -First 1
}
if (!(Find-Iscc)) { Run choco install innosetup -y --no-progress }
$iscc = Find-Iscc
if (!$iscc) { throw 'Inno Setup not found' }
Run $iscc /Q "/DAppVersion=$ver" "/DSource=$rel" "/O$root\dist" packaging\etch.iss
Get-ChildItem "$root\dist" | Select-Object Name, Length
