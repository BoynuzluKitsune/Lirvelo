param([string]$OutputDirectory = 'build/installer')
$ErrorActionPreference = 'Stop'
Set-Location "$PSScriptRoot/.."

$versionLine = Select-String '^version: (\d+\.\d+\.\d+)\+\d+$' pubspec.yaml
if (!$versionLine) { throw 'Invalid pubspec version' }
$version = $versionLine.Matches[0].Groups[1].Value

$release = 'build/windows/x64/runner/Release'
foreach ($file in 'lirvelo.exe', 'rust_lib_lirvelo.dll', 'flutter_windows.dll', 'data/flutter_assets', 'data/app.so') {
  if (!(Test-Path "$release/$file")) { throw "Missing $file" }
}
if (!(Get-ChildItem "$release/*mpv*.dll")) { throw 'Missing mpv runtime' }
if ((Get-Item "$release/lirvelo.exe").VersionInfo.ProductVersion -ne $version) {
  throw "Rebuild the Windows runner for v$version before packaging."
}

# Ship the x64 redistributable runtime app-local for clean Windows machines.
$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
$vs = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
$crt = Get-Item "$vs\VC\Redist\MSVC\*\x64\Microsoft.VC*.CRT" | Sort-Object FullName -Descending | Select-Object -First 1
if (!$crt) { throw 'Missing the MSVC x64 redistributable' }
Copy-Item "$($crt.FullName)\*.dll" $release -Force

$job = (New-Item -ItemType Directory -Path ("build/installer/" + [guid]::NewGuid().ToString('N'))).FullName
$payloadZip = Join-Path $job 'LirveloPayload.zip'
$staging = Join-Path $job 'staging'
New-Item -ItemType Directory -Force -Path $staging | Out-Null
Copy-Item "$release\*" $staging -Recurse -Force
if (Test-Path 'LICENSE') { Copy-Item 'LICENSE' $staging -Force }
if (Test-Path 'NOTICE') { Copy-Item 'NOTICE' $staging -Force }
if (Test-Path 'THIRD_PARTY_LICENSES.md') { Copy-Item 'THIRD_PARTY_LICENSES.md' $staging -Force }


$csc = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (!(Test-Path $csc)) { throw "Missing .NET 4.8 C# compiler: $csc" }

New-Item -ItemType Directory -Force -Path $OutputDirectory | Out-Null
$outExe = Join-Path $OutputDirectory "Lirvelo-v$version-Windows-x64-Setup.exe"

$wpfDir = 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\WPF'
$versionSource = Join-Path $job 'AppVersion.cs'
Set-Content -LiteralPath $versionSource -Encoding ascii -Value @"
using System.Reflection;
[assembly: AssemblyTitle("Lirvelo Setup")]
[assembly: AssemblyDescription("Lirvelo Desktop Music Player Setup")]
[assembly: AssemblyCompany("BoynuzluKitsune")]
[assembly: AssemblyProduct("Lirvelo")]
[assembly: AssemblyCopyright("Copyright (C) 2026 BoynuzluKitsune")]
[assembly: AssemblyVersion("$version.0")]
[assembly: AssemblyFileVersion("$version.0")]
[assembly: AssemblyInformationalVersion("$version")]
"@
$cscArgs = @(
  '/nologo',
  '/codepage:65001',
  '/target:winexe',
  '/platform:x64',
  '/optimize+',
  '/win32icon:windows\runner\resources\app_icon.ico',
  '/resource:windows\runner\resources\app_icon.ico,Lirvelo.ico',
  "/r:$wpfDir\PresentationCore.dll",
  "/r:$wpfDir\PresentationFramework.dll",
  "/r:$wpfDir\WindowsBase.dll",
  '/r:System.Xaml.dll',
  '/r:System.IO.Compression.dll',
  '/r:System.IO.Compression.FileSystem.dll',
  $versionSource
  'windows\setup\InstallFiles.cs'
  'windows\setup\LirveloSetup.cs'
)
& $csc "/out:$staging\LirveloUninstall.exe" @cscArgs
if ($LASTEXITCODE -ne 0) { throw 'Uninstaller compilation failed' }
Add-Type -AssemblyName System.IO.Compression.FileSystem
[System.IO.Compression.ZipFile]::CreateFromDirectory($staging, $payloadZip, [System.IO.Compression.CompressionLevel]::Optimal, $false)
& $csc "/resource:$payloadZip,LirveloPayload.zip" "/out:$job\Setup.exe" @cscArgs
if ($LASTEXITCODE -ne 0) { throw 'Installer compilation failed' }
Copy-Item -LiteralPath "$job\Setup.exe" -Destination $outExe -Force
if ((Split-Path $job -Parent) -eq (Resolve-Path 'build/installer').Path) {
  Remove-Item -LiteralPath $job -Recurse -Force
}
Write-Host "Built bespoke installer: $outExe"
