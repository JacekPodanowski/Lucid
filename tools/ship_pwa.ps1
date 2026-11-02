# Builds the PWA and publishes pwa/dist as a single fresh commit on the branch `pwa` of the PUBLIC repo
# JacekPodanowski/Lucid-releases (plain git, Jacek's account via Git Credential Manager; the `main` branch with
# the APK/IPA is not touched). vps1 pulls that branch every 2 minutes (RealSites: VPS/ON_SERVER/lucid_pwa_sync.sh, folder /opt/lucid-pwa) and
# serves it at https://lucid-app.realsites.pl/, so a new PWA version needs NO RealSites deploy. The app shows
# "Jest nowa wersja" by comparing its build id with /version.json.
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools\ship_pwa.ps1          build + push (only on the owner's word)
#   ... -DryRun                                                                      build only, nothing is pushed
param(
  [string]$Account = 'JacekPodanowski',
  [string]$Repo = 'Lucid-releases',
  [switch]$DryRun
)
$ErrorActionPreference = 'Stop'
$lucid = Split-Path $PSScriptRoot -Parent

Push-Location (Join-Path $lucid 'pwa')
try {
  npm run build
  if ($LASTEXITCODE -ne 0) { throw 'PWA build failed' }
} finally { Pop-Location }

$dist = Join-Path $lucid 'pwa\dist'
foreach ($f in 'index.html', 'version.json', 'sw.js') {
  if (-not (Test-Path (Join-Path $dist $f))) { throw "pwa/dist/$f missing" }
}
$mb = (Get-ChildItem $dist -Recurse -File | Measure-Object Length -Sum).Sum / 1MB
Write-Host ("Built {0}, {1:N1} MB" -f (Get-Content (Join-Path $dist 'version.json') -Raw).Trim(), $mb)
if ($DryRun) { Write-Host 'Dry run: nothing pushed.'; return }

$tmp = Join-Path ([IO.Path]::GetTempPath()) ('lucid-pwa-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmp | Out-Null
try {
  Copy-Item (Join-Path $dist '*') $tmp -Recurse
  $url = "https://github.com/$Account/$Repo.git"
  $gitArgs = @('-c', 'core.autocrlf=false', '-c', "user.name=$Account", '-c', "user.email=$Account@users.noreply.github.com",
               '-c', 'http.postBuffer=524288000')
  git -C $tmp init -q -b pwa
  git -C $tmp @gitArgs add -A
  git -C $tmp @gitArgs commit -q -m 'Lucid PWA build'
  # index.html and version.json are in the same commit, so the server never sees one without the other.
  git -C $tmp @gitArgs push --force $url pwa
  if ($LASTEXITCODE -ne 0) { throw "Push failed. Check that $url exists and that Git Credential Manager is signed in as $Account." }
  Write-Host "Pushed branch pwa. vps1 picks it up within about 2 minutes."
} finally {
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}
