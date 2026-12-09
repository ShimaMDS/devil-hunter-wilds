# Builds DevilHunterWildsAudio.dll (x64, static CRT, Lua 5.4.3 + miniaudio compiled in), builds and runs the null-device
# test, and copies the DLL to ..\src\reframework\plugins\ (never into the game: tools\install.ps1 does that).
# Usage: powershell -File build.ps1 [-Clean] [-NoTest]
param([switch]$Clean, [switch]$NoTest)
$ErrorActionPreference = 'Stop'
$native = $PSScriptRoot
$dhw = Split-Path $native -Parent
$tp = Join-Path $native 'third_party'
$luaSrc = Join-Path $tp 'lua-5.4.3\src'
$maDir = Join-Path $tp 'miniaudio'
$apiDir = Join-Path $tp 'reframework-api-dl'
$vorbisDir = Join-Path $tp 'stb_vorbis'
$out = Join-Path $native 'build'

# --- inputs -----------------------------------------------------------------------------------------------------
if (-not (Test-Path (Join-Path $luaSrc 'lua.h'))) {
    $tgz = Join-Path $tp 'lua-5.4.3-dl\lua-5.4.3.tar.gz'
    Write-Host "extracting $tgz"
    tar -xzf $tgz -C $tp
}
foreach ($f in @((Join-Path $luaSrc 'lua.h'), (Join-Path $maDir 'miniaudio.h'), (Join-Path $apiDir 'API.h'), (Join-Path $vorbisDir 'stb_vorbis.c'))) {
    if (-not (Test-Path $f)) { throw "missing build input: $f" }
}

# --- MSVC environment (vswhere -> vcvars64.bat) -----------------------------------------------------------------
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
$vs = & $vswhere -products * -latest -property installationPath
if (-not $vs) { throw 'Visual Studio / Build Tools not found (vswhere)' }
$vcvars = Join-Path $vs 'VC\Auxiliary\Build\vcvars64.bat'
Write-Host "vcvars: $vcvars"
cmd /c "`"$vcvars`" >nul && set" | ForEach-Object {
    if ($_ -match '^([^=]+)=(.*)$') { Set-Item -Path "env:$($Matches[1])" -Value $Matches[2] }
}

if ($Clean -and (Test-Path $out)) { Remove-Item $out -Recurse -Force }
New-Item -ItemType Directory -Force (Join-Path $out 'lua') | Out-Null
Push-Location $out
try {
    $common = @('/nologo', '/O2', '/MT', '/TC', '/W3', '/D_CRT_SECURE_NO_WARNINGS', '/DNDEBUG')
    function Run($exe, $argList) {
        & $exe @argList
        if ($LASTEXITCODE -ne 0) { throw "$exe failed ($LASTEXITCODE)" }
    }

    # --- Lua 5.4.3 (all of src except lua.c / luac.c) as a static lib -------------------------------------------
    $luaLib = Join-Path $out 'lua543.lib'
    if (-not (Test-Path $luaLib)) {
        Write-Host 'compiling Lua 5.4.3 ...'
        $srcs = Get-ChildItem $luaSrc -Filter '*.c' | Where-Object { $_.Name -notin 'lua.c', 'luac.c' } | ForEach-Object FullName
        Run cl ($common + @('/c', '/Fo:lua\') + $srcs)
        $objs = @(Get-ChildItem (Join-Path $out 'lua') -Filter '*.obj' | ForEach-Object FullName)
        Run lib (@('/nologo', "/OUT:$luaLib") + $objs)
    }

    # --- our code (dhw_audio.c carries the miniaudio implementation: the slow one) ------------------------------
    $inc = @("/I$luaSrc", "/I$maDir", "/I$apiDir", "/I$vorbisDir", "/I$(Join-Path $native 'src')")
    $audioObj = Join-Path $out 'dhw_audio.obj'
    $audioSrc = Join-Path $native 'src\dhw_audio.c'
    if ((-not (Test-Path $audioObj)) -or ((Get-Item $audioSrc).LastWriteTime -gt (Get-Item $audioObj).LastWriteTime) -or
        ((Get-Item (Join-Path $native 'src\dhw_audio.h')).LastWriteTime -gt (Get-Item $audioObj).LastWriteTime)) {
        Write-Host 'compiling dhw_audio.c (miniaudio implementation, ~30 s) ...'
        Run cl ($common + $inc + @('/c', "/Fo:$audioObj", $audioSrc))
    }
    $vorbisObj = Join-Path $out 'dhw_stbvorbis.obj'
    if ((-not (Test-Path $vorbisObj)) -or ((Get-Item (Join-Path $native 'src\dhw_stbvorbis.c')).LastWriteTime -gt (Get-Item $vorbisObj).LastWriteTime)) {
        Write-Host 'compiling stb_vorbis ...'
        Run cl ($common + $inc + @('/c', "/Fo:$vorbisObj", (Join-Path $native 'src\dhw_stbvorbis.c')))
    }
    $capObj = Join-Path $out 'dhw_capture.obj'
    Write-Host 'compiling dhw_capture.c ...'
    Run cl ($common + $inc + @('/c', "/Fo:$capObj", (Join-Path $native 'src\dhw_capture.c')))
    Write-Host 'compiling plugin.c ...'
    # plugin.c is compiled as C++ (/TP): API.h has an empty struct that C rejects. No exceptions, no RTTI.
    $cpp = @('/nologo', '/O2', '/MT', '/TP', '/W3', '/D_CRT_SECURE_NO_WARNINGS', '/DNDEBUG', '/GR-')
    Run cl ($cpp + $inc + @('/c', "/Fo:$(Join-Path $out 'plugin.obj')", (Join-Path $native 'src\plugin.c')))

    Write-Host 'linking DevilHunterWildsAudio.dll ...'
    $dll = Join-Path $out 'DevilHunterWildsAudio.dll'
    Run link @('/nologo', '/DLL', "/OUT:$dll", $audioObj, $vorbisObj, $capObj, (Join-Path $out 'plugin.obj'), $luaLib, 'kernel32.lib', 'user32.lib', 'ole32.lib')

    # --- test ----------------------------------------------------------------------------------------------------
    Write-Host 'compiling test_audio.c ...'
    $testExe = Join-Path $out 'test_audio.exe'
    Run cl ($common + $inc + @("/Fe:$testExe", "/Fo:$(Join-Path $out 'test_audio.obj')", (Join-Path $native 'test\test_audio.c'), '/link', $audioObj, $vorbisObj, $capObj, $luaLib, 'kernel32.lib', 'user32.lib', 'ole32.lib'))

    if (-not $NoTest) {
        $flac = Get-ChildItem (Join-Path $dhw 'src\reframework\data\DevilHunterWilds\sound') -Recurse -Filter '*.flac' -ErrorAction SilentlyContinue | Select-Object -First 1
        $testArgs = @((Join-Path $native 'test\test_audio.lua'))
        $testArgs += $(if ($flac) { $flac.FullName } else { '' })
        $testArgs += (Join-Path $native 'test\test_audio_b4.lua')
        Write-Host "running test_audio.exe $($testArgs -join ' ')"
        # run from the build dir: the test writes and removes its two tone WAVs in the current directory
        & $testExe @testArgs
        if ($LASTEXITCODE -ne 0) { throw "test_audio failed ($LASTEXITCODE)" }
    }
} finally {
    Pop-Location
}

# --- stage for the install script -----------------------------------------------------------------------------------
$dest = Join-Path $dhw 'src\reframework\plugins'
New-Item -ItemType Directory -Force $dest | Out-Null
Copy-Item (Join-Path $out 'DevilHunterWildsAudio.dll') $dest -Force
Write-Host ("staged {0} ({1:N0} bytes)" -f (Join-Path $dest 'DevilHunterWildsAudio.dll'), (Get-Item (Join-Path $dest 'DevilHunterWildsAudio.dll')).Length)
