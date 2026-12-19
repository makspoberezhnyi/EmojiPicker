# Builds the Windows installer: windows\dist\EmojiPicker-<version>-x64.msi
# Publishes a self-contained single-file EmojiPicker.exe (no .NET needed on the target machine), then wraps it in an MSI.
# Usage (from anywhere):  powershell -ExecutionPolicy Bypass -File windows\scripts\build_installer.ps1 [-Version 1.2.0]
param([string]$Version = '')
$ErrorActionPreference = 'Stop'
$versionArgs = @()
if ($Version) { $versionArgs = @("-p:Version=$Version") }
$root = Resolve-Path (Join-Path $PSScriptRoot '..')
$dist = Join-Path $root 'dist'
$publish = Join-Path $dist 'publish'

if (Test-Path $publish) { Remove-Item -Recurse -Force $publish }

Write-Host '==> Publishing EmojiPicker.exe (self-contained, win-x64)'
dotnet publish (Join-Path $root 'src\EmojiPicker') -c Release -r win-x64 --self-contained `
    -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true -p:EnableCompressionInSingleFile=true `
    -p:DebugType=none -o $publish -nologo @versionArgs
if ($LASTEXITCODE -ne 0) { throw 'dotnet publish failed' }

Write-Host '==> Building MSI'
dotnet build (Join-Path $root 'installer\EmojiPicker.Installer.wixproj') -c Release "-p:PublishDir=$publish\" -o $dist -nologo @versionArgs
if ($LASTEXITCODE -ne 0) { throw 'MSI build failed' }

Get-ChildItem $dist -Filter *.msi | ForEach-Object { Write-Host "==> Built $($_.FullName) ($([math]::Round($_.Length / 1MB, 1)) MB)" }
