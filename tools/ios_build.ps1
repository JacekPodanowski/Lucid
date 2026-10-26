# Builds the iOS app on GitHub (macOS runner) with the AGENTS' account and
# downloads the unsigned IPA to build\ios-ipa\Lucid-unsigned.ipa, then copies it to
# releases\ios\Lucid-<version>.ipa and releases\ios\Lucid-latest.ipa.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools\ios_build.ps1
#   ... -Upload      signed build to TestFlight instead (needs the secrets in docs\IOS.md)
#   ... -SkipLocal   skip the local analyze + test gate (only when it just passed)
#
# Order matters (runner minutes are expensive): flutter analyze and flutter test run
# LOCALLY first; nothing is pushed if they fail.
# Pushes by URL (no git remote is added, so VS Code / other git tools see nothing) and
# only a history-free snapshot of HEAD (the real history holds old model files).
# gh is logged in ONLY as the agents' account (motylica2); the script refuses any other.
# Per ~/.claude/CLAUDE.md the agent asks Jacek once before running this.
param(
  [switch]$Upload,
  [switch]$SkipLocal,
  [string]$OutDir = (Join-Path (Split-Path $PSScriptRoot -Parent) 'build\ios-ipa')
)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
Set-Location $root

$ghDir = 'C:\Program Files\GitHub CLI'
if (Test-Path $ghDir) { $env:Path += ";$ghDir" }
$login = gh api user --jq .login
if ($login -ne 'motylica2') { throw "gh is logged in as '$login', expected the agents' account motylica2." }
$repo = 'motylica2/Lucid'
$url = "https://github.com/$repo.git"

if (-not $SkipLocal) {
  Write-Host 'Local gate: flutter analyze'
  flutter analyze | Out-Host
  if ($LASTEXITCODE -ne 0) { throw 'flutter analyze failed: not pushing.' }
  Write-Host 'Local gate: flutter test'
  flutter test | Out-Host
  if ($LASTEXITCODE -ne 0) { throw 'flutter test failed: not pushing.' }
}

# History-free snapshot of HEAD on top of the CI repo's current main.
$parent = (git ls-remote $url refs/heads/main) -split '\s+' | Select-Object -First 1
$commitArgs = @('commit-tree', 'HEAD^{tree}', '-m', "Lucid snapshot for CI ($(git rev-parse --short HEAD))")
if ($parent) { $commitArgs += @('-p', $parent) }
$snapshot = git @commitArgs
Write-Host "Pushing snapshot $snapshot to $repo..."
# The gh credential helper is used for this push only, so origin keeps the default account.
git -c credential.helper= -c 'credential.helper=!gh auth git-credential' push $url "${snapshot}:refs/heads/main" | Out-Host

$flag = if ($Upload) { 'true' } else { 'false' }
gh workflow run ios.yml --repo $repo --ref main -f upload=$flag
Start-Sleep -Seconds 8
$runId = gh run list --repo $repo --workflow ios.yml --limit 1 --json databaseId --jq '.[0].databaseId'
Write-Host "Run $runId started: https://github.com/$repo/actions/runs/$runId"
gh run watch $runId --repo $repo --exit-status | Out-Host
if ($LASTEXITCODE -ne 0) { throw "iOS build failed: gh run view $runId --repo $repo --log-failed" }

if (-not $Upload) {
  if (Test-Path $OutDir) { Remove-Item $OutDir -Recurse -Force }
  gh run download $runId --repo $repo --name Lucid-unsigned-ipa --dir $OutDir
  $ipa = Join-Path $OutDir 'Lucid-unsigned.ipa'
  Write-Host "IPA: $ipa"

  # releases\ios (the owner deploys from releases\; releases\android belongs to the Android build).
  $version = ((Select-String -Path (Join-Path $root 'pubspec.yaml') -Pattern '^version:\s*(\S+)').Matches[0].Groups[1].Value) -replace '\+.*$', ''
  $rel = Join-Path $root 'releases\ios'
  New-Item -ItemType Directory -Force $rel | Out-Null
  Copy-Item $ipa (Join-Path $rel "Lucid-$version.ipa") -Force
  Copy-Item $ipa (Join-Path $rel 'Lucid-latest.ipa') -Force
  Write-Host "Copied to $rel (Lucid-$version.ipa, Lucid-latest.ipa)"
}
