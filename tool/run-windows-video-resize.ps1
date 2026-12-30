param([string]$BuildDirectory = 'build/windows/x64')

$ErrorActionPreference = 'Stop'
$repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$buildRoot = [IO.Path]::GetFullPath((Join-Path $repoRoot $BuildDirectory))
$angle = Join-Path $buildRoot 'ANGLE'
$patched = Join-Path $buildRoot 'media_kit_video_80b'
$testSource = Join-Path $repoRoot 'tool/native_tests/windows_resize_texture_state_test.cpp'
$intermediate = Join-Path $buildRoot 'windows_resize_texture_state_test'
if (!(Test-Path -LiteralPath $angle -PathType Container)) {
  throw "Missing ANGLE SDK at $angle. Build Windows once before running this regression."
}
if (!(Test-Path -LiteralPath (Join-Path $patched 'media_kit_video_frame_state.h'))) {
  throw "Missing patched Windows plugin sources at $patched. Build Windows once before running this regression."
}

if (!(Get-Command cl.exe -ErrorAction SilentlyContinue)) {
  $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
  if (!(Test-Path -LiteralPath $vswhere)) {
    throw 'Visual Studio C++ compiler is unavailable and vswhere.exe was not found.'
  }
  $visualStudio = & $vswhere -latest -products '*' -property installationPath
  if (!$visualStudio) { throw 'No Visual Studio installation was found.' }
  $devShell = Join-Path $visualStudio 'Common7/Tools/Launch-VsDevShell.ps1'
  if (!(Test-Path -LiteralPath $devShell)) {
    throw "Missing Visual Studio C++ developer shell at $devShell."
  }
  & $devShell -Arch amd64 -HostArch amd64 -SkipAutomaticLocation | Out-Null
}

$output = Join-Path $buildRoot 'windows_resize_texture_state_test.exe'
New-Item -ItemType Directory -Force -Path $intermediate | Out-Null
Push-Location $intermediate
try {
  & cl.exe /nologo /std:c++17 /EHsc /W4 /WX /MT /DUNICODE /D_UNICODE /D_DISABLE_CONSTEXPR_MUTEX_CONSTRUCTOR "/I$patched" "/I$angle/include" $testSource (Join-Path $patched 'angle_surface_manager.cc') (Join-Path $patched 'utils.cc') "/Fo$intermediate/" "/Fe:$output" /link (Join-Path $angle 'lib/libEGL.dll.lib') (Join-Path $angle 'lib/libGLESv2.dll.lib') user32.lib
} finally {
  Pop-Location
}
if ($LASTEXITCODE -ne 0) { throw 'Windows video resize regression did not compile.' }

$oldPath = $env:PATH
try {
  $env:PATH = "$angle;$oldPath"
  & $output
  if ($LASTEXITCODE -ne 0) { throw 'Windows video resize regression failed.' }
} finally {
  $env:PATH = $oldPath
}
