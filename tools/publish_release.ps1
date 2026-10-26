# Copies the signed release APKs to releases\android (run after `flutter build apk --release --split-per-abi`).
# The iOS IPA goes to releases\ios (tools\ios_build.ps1). The owner deploys to the web from releases\.
$root = Split-Path $PSScriptRoot -Parent
$v = ((Select-String -Path "$root\pubspec.yaml" -Pattern '^version:\s*(\S+)').Matches[0].Groups[1].Value) -replace '\+.*',''
$src = "$root\build\app\outputs\flutter-apk"
$dst = "$root\releases\android"
New-Item -ItemType Directory -Force $dst | Out-Null
Get-ChildItem $dst -Filter *.apk | Remove-Item
foreach ($abi in 'arm64-v8a','armeabi-v7a','x86_64') {
  Copy-Item "$src\app-$abi-release.apk" "$dst\Lucid-$v-$abi.apk"
}
Copy-Item "$src\app-arm64-v8a-release.apk" "$dst\Lucid-latest.apk"
Write-Host "Published Lucid $v to $dst"
