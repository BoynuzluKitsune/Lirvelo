param([string]$Setup)
$ErrorActionPreference = 'Stop'
$exe = Join-Path $env:TEMP ("LirveloSetupTests-" + [guid]::NewGuid() + ".exe")
try {
  & "$env:windir\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /codepage:65001 "/out:$exe" "$PSScriptRoot\..\windows\setup\InstallFiles.cs" "$PSScriptRoot\..\windows\setup\InstallFilesTests.cs"
  if ($LASTEXITCODE) { throw 'Setup test compilation failed' }
  if ($Setup) {
    & $exe (Resolve-Path -LiteralPath $Setup).Path "$PSScriptRoot\..\build\windows\x64\runner\Release\data\app.so"
  } else {
    & $exe
  }
  if ($LASTEXITCODE) { throw 'Setup checks failed' }
} finally {
  if (Test-Path -LiteralPath $exe) { Remove-Item -LiteralPath $exe }
}
