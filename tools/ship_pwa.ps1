# Builds the PWA and copies pwa/dist into the YES repo (served at lucid-app.youreasysite.pl).
# Does NOT commit or push: deploy afterwards with `bash VPS/ship.sh --tests` in YES, only on the owner's word.
$ErrorActionPreference = 'Stop'
$lucid = Split-Path $PSScriptRoot -Parent
$target = Join-Path (Split-Path $lucid -Parent) 'YES\YourEasySite\FRONTEND\public\lucid-app'
if (-not (Test-Path (Split-Path $target -Parent))) { throw "YES not found at $target" }

Push-Location (Join-Path $lucid 'pwa')
try {
    npm run build
    if ($LASTEXITCODE -ne 0) { throw 'PWA build failed' }
} finally { Pop-Location }

$dist = Join-Path $lucid 'pwa\dist'
if (-not (Test-Path (Join-Path $dist 'index.html'))) { throw 'pwa/dist/index.html missing' }
if (Test-Path $target) { Remove-Item $target -Recurse -Force }
New-Item -ItemType Directory $target | Out-Null
Copy-Item (Join-Path $dist '*') $target -Recurse
Write-Host "Copied to $target"
