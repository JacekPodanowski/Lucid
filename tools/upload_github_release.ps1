# Pushes the newest builds from releases\android and releases\ios to the PUBLIC repo
# JacekPodanowski/Lucid-releases (binaries only, no source) with plain git, as Jacek's own account
# (Git Credential Manager). No gh, no API, no token handling here; `gh` stays on the agents account.
#
# The Lucid website links to fixed addresses that always point to the newest files:
#   https://github.com/JacekPodanowski/Lucid-releases/raw/main/Lucid-latest.apk
#   https://github.com/JacekPodanowski/Lucid-releases/raw/main/Lucid-latest.ipa
#   https://raw.githubusercontent.com/JacekPodanowski/Lucid-releases/main/version.json  (version, sizes, date)
#
# One-time setup (Jacek, in the browser): create an EMPTY PUBLIC repo JacekPodanowski/Lucid-releases
# (no README, no license, no .gitignore).
#
# Run after tools\publish_release.ps1 (and tools\ios_build.ps1 if the IPA changed):
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools\upload_github_release.ps1
#   -DryRun lists what would be pushed.
#
# Every run pushes a fresh single-commit snapshot (force push) so the repo never grows past one copy of
# the files (GitHub also warns above 50 MB per file, so x86_64 / old-versioned APKs are not pushed).
# A temp folder is used; the Lucid repo's own git config and remotes are never touched.
param(
  [string]$Account = 'JacekPodanowski',
  [string]$Repo = 'Lucid-releases',
  [switch]$DryRun
)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$version = ((Select-String -Path "$root\pubspec.yaml" -Pattern '^version:\s*(\S+)').Matches[0].Groups[1].Value) -replace '\+.*', ''

$items = @(
  @{ Src = "$root\releases\android\Lucid-latest.apk";                Dst = 'Lucid-latest.apk';                Key = 'android'; Required = $true },
  @{ Src = "$root\releases\android\Lucid-$version-armeabi-v7a.apk";  Dst = 'Lucid-latest-armeabi-v7a.apk';   Key = 'android32'; Required = $false },
  @{ Src = "$root\releases\ios\Lucid-latest.ipa";                    Dst = 'Lucid-latest.ipa';                Key = 'ios';     Required = $false }
)
foreach ($i in $items) {
  $i.Exists = Test-Path $i.Src
  if ($i.Required -and -not $i.Exists) { throw "$($i.Src) is missing (run tools\publish_release.ps1 first)." }
  if (-not $i.Exists) { Write-Warning "Skipping $($i.Dst): $($i.Src) not found." }
}
$send = $items | Where-Object { $_.Exists }
foreach ($i in $send) {
  $mb = (Get-Item $i.Src).Length / 1MB
  if ($mb -ge 95) { throw "$($i.Dst) is $([math]::Round($mb,1)) MB; GitHub rejects files over 100 MB." }
  Write-Host ("  {0}  ({1:N1} MB)" -f $i.Dst, $mb)
}
Write-Host "Version $version -> https://github.com/$Account/$Repo (public, binaries only)"
if ($DryRun) { Write-Host "Dry run: nothing pushed."; return }

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("lucid-releases-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmp | Out-Null
try {
  $meta = [ordered]@{ version = $version; updated = (Get-Date -Format 'yyyy-MM-dd'); files = [ordered]@{} }
  foreach ($i in $send) {
    Copy-Item $i.Src (Join-Path $tmp $i.Dst)
    $meta.files[$i.Key] = [ordered]@{ file = $i.Dst; mb = [math]::Round((Get-Item $i.Src).Length / 1MB, 1) }
  }
  [IO.File]::WriteAllText((Join-Path $tmp 'version.json'), ($meta | ConvertTo-Json -Depth 4), (New-Object Text.UTF8Encoding($false)))
  [IO.File]::WriteAllText((Join-Path $tmp 'README.md'), "# Lucid releases`n`nRelease builds of the Lucid dream journal (Android APK, experimental unsigned iOS IPA). Binaries only, no source code here.`n`nCurrent version: $version`n", (New-Object Text.UTF8Encoding($false)))

  $license = @"
Lucid - release builds
Copyright (c) $((Get-Date).Year) Jacek Podanowski. All rights reserved.

You may download and use Lucid for personal, non-commercial purposes.
You may not redistribute, re-host, sell, modify, decompile or reverse engineer
the files in this repository, or publish derived versions, without written
permission from the copyright holder.

The software is provided "as is", without warranty of any kind. The author is
not liable for any damage or data loss arising from its use.

Lucid includes third-party open-source components (for example Flutter,
ONNX Runtime and sherpa-onnx), which remain under their own licenses; the list
is shown in the app's license page.
"@
  [IO.File]::WriteAllText((Join-Path $tmp 'LICENSE'), ($license -replace "`r`n", "`n"), (New-Object Text.UTF8Encoding($false)))

  # One big push of ~110 MB timed out (HTTP 408) on a slow upload, so push in small steps: text files first
  # (force, replaces the old history), then each binary on its own, and version.json LAST so the site only
  # advertises a version once its files are online.
  $url = "https://github.com/$Account/$Repo.git"
  $gitArgs = @('-c', 'core.autocrlf=false', '-c', "user.name=$Account", '-c', "user.email=$Account@users.noreply.github.com",
               '-c', 'http.postBuffer=524288000', '-c', 'http.lowSpeedLimit=0', '-c', 'http.lowSpeedTime=999999')
  $steps = @(,@('LICENSE', 'README.md'))
  foreach ($i in ($send | Sort-Object { (Get-Item $_.Src).Length })) { $steps += ,@($i.Dst) }
  $steps += ,@('version.json')

  git -C $tmp init -q -b main
  $first = $true
  foreach ($step in $steps) {
    foreach ($f in $step) { git -C $tmp @gitArgs add -- $f }
    git -C $tmp @gitArgs commit -q -m "Lucid ${version}: $($step -join ', ')"
    Write-Host "Pushing $($step -join ', ') ..."
    $pushed = $false
    foreach ($try in 1..3) {
      if ($first) { git -C $tmp @gitArgs push --force $url main } else { git -C $tmp @gitArgs push $url main }
      if ($LASTEXITCODE -eq 0) { $pushed = $true; break }
      Write-Warning "Push attempt $try failed; retrying..."
    }
    if (-not $pushed) { throw "Push failed. Check that $url exists and is a public repo, and that Git Credential Manager is signed in as $Account (a 'Repository not found' error usually means the wrong stored account). Run the script again to retry." }
    $first = $false
  }

  Write-Host "Done. Links for the website:"
  Write-Host "  https://github.com/$Account/$Repo/raw/main/Lucid-latest.apk"
  Write-Host "  https://github.com/$Account/$Repo/raw/main/Lucid-latest.ipa"
} finally {
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}
