# Uploads the arm64 release APK as the newest GitHub Release of the PUBLIC repo JacekPodanowski/Lucid.
# The Lucid website links to the stable address that always serves the newest release:
#   https://github.com/JacekPodanowski/Lucid/releases/latest/download/Lucid-latest.apk
# (the APK is never in git, so the repo does not grow). The site's downloads.js (version, sizeMb) is updated by hand.
#
# Build first:  flutter build apk --release --target-platform android-arm64
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools\upload_github_release.ps1 [-Notes "..."] [-DryRun]
param(
  [string]$Repo = 'JacekPodanowski/Lucid',
  [string]$Notes = 'Lucid dream journal, Android (arm64). Free, open source, offline.',
  [switch]$DryRun
)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$version = ((Select-String -Path "$root\pubspec.yaml" -Pattern '^version:\s*(\S+)').Matches[0].Groups[1].Value) -replace '\+.*', ''
$apk = "$root\build\app\outputs\flutter-apk\app-release.apk"
if (-not (Test-Path $apk)) { throw "$apk is missing (flutter build apk --release --target-platform android-arm64)." }
$mb = [math]::Round((Get-Item $apk).Length / 1MB, 1)
Write-Host "Lucid $version ($mb MB) -> https://github.com/$Repo/releases"
if ($DryRun) { Write-Host 'Dry run: nothing uploaded.'; return }
$named = Join-Path $env:TEMP "Lucid-latest.apk"   # the asset name is the file name (a #label is only a caption)
Copy-Item $apk $named -Force
gh release create "v$version" $named --repo $Repo --title "Lucid $version" --notes $Notes --latest
if ($LASTEXITCODE -ne 0) { Remove-Item $named -ErrorAction SilentlyContinue; throw 'gh release create failed.' }
Remove-Item $named -ErrorAction SilentlyContinue
Write-Host "Done: https://github.com/$Repo/releases/latest/download/Lucid-latest.apk"
