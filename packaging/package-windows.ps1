param(
    [string]$MakeNsis = "${env:ProgramFiles(x86)}\NSIS\makensis.exe",
    [string]$Version = '0.1.0'
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$app = Join-Path $root 'client/build/windows/x64/runner/Release'
if (-not (Test-Path -LiteralPath (Join-Path $app 'paper_shuffle.exe'))) {
    throw 'Build the Windows release before packaging.'
}

$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
$visualStudio = & $vswhere -latest -products '*' -property installationPath
$crt = Get-ChildItem -Path "$visualStudio\VC\Redist\MSVC\*\x64\Microsoft.VC143.CRT" -Directory |
    Sort-Object FullName -Descending | Select-Object -First 1
if (-not $crt) { throw 'Microsoft Visual C++ x64 redistributable files were not found.' }
Get-ChildItem -LiteralPath $crt.FullName -Filter '*.dll' | Copy-Item -Destination $app

$out = Join-Path $root 'dist'
New-Item -ItemType Directory -Force -Path $out | Out-Null
& $MakeNsis "/DAPP_VERSION=$Version" "/DAPP_DIR=$app" `
    "/DOUTPUT_FILE=$out\PaperShuffle-$Version-Windows-x64.exe" (Join-Path $PSScriptRoot 'paper-shuffle.nsi')
if ($LASTEXITCODE -ne 0) { throw "NSIS failed with exit code $LASTEXITCODE." }
