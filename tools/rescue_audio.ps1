<#
.SYNOPSIS
  Rescues audio and metadata from the old Lucid backup zips (app format version 1-3).

.DESCRIPTION
  For every lucid*.zip in -BackupDir:
    - opens the zip read-only and streams data.json and every audio/* entry to
      -RescueDir\<zip name>\ (no whole-zip or whole-file loading; the zips are never written);
    - checks each extracted audio file (WAV: RIFF/WAVE header, fmt chunk, declared data
      length against the real file size; M4A: MP4 box structure; all: size > 1 KB);
    - writes -RescueDir\<zip name>\recordings.csv (one row per entry, for finding a recording by title);
  and writes -RescueDir\report.csv (one row per audio file, all zips).
  CSV columns are separated by ';' and saved as UTF-8 with BOM, so Polish Excel opens them directly.

.EXAMPLE
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File tools\rescue_audio.ps1
#>
param(
    [string]$BackupDir = 'C:\Users\Jacek\Downloads\LucidBackups',
    [string]$RescueDir = 'C:\Users\Jacek\LucidRescue'
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$inv = [System.Globalization.CultureInfo]::InvariantCulture
$utf8 = [System.Text.Encoding]::UTF8
$ascii = [System.Text.Encoding]::ASCII
$minBytes = 1024

function New-Result([bool]$valid, [string]$format, [string]$reason, $seconds) {
    [pscustomobject]@{ Valid = $valid; Format = $format; Reason = $reason; Seconds = $seconds }
}

function Read-Ascii($br, [int]$n) {
    $bytes = $br.ReadBytes($n)
    return $ascii.GetString($bytes)
}

function Get-BE([byte[]]$b) {
    $v = [long]0
    foreach ($x in $b) { $v = ($v -shl 8) -bor [long]$x }
    return $v
}

# Streams one zip entry to a file on disk (1 MB buffer, never the whole entry in memory).
function Copy-ZipEntry($entry, [string]$dest) {
    $in = $entry.Open()
    try {
        $out = [System.IO.File]::Create($dest)
        try { $in.CopyTo($out, 1048576) } finally { $out.Dispose() }
    } finally { $in.Dispose() }
}

function Test-Wav([string]$path, [long]$size) {
    $fs = [System.IO.File]::OpenRead($path)
    $br = New-Object System.IO.BinaryReader($fs)
    try {
        if ($size -lt 44) { return New-Result $false 'WAV' 'shorter than a WAV header' $null }
        $riff = Read-Ascii $br 4
        $riffSize = [long]$br.ReadUInt32()
        $wave = Read-Ascii $br 4
        if ($riff -ne 'RIFF' -or $wave -ne 'WAVE') {
            return New-Result $false 'WAV' 'no RIFF/WAVE header' $null
        }

        $fmtOk = $false
        $fmtText = 'no fmt chunk'
        $byteRate = [long]0
        $dataLen = $null
        $dataStart = [long]0
        $pos = [long]12
        while ($pos + 8 -le $size) {
            $fs.Position = $pos
            $id = Read-Ascii $br 4
            $len = [long]$br.ReadUInt32()
            $body = $pos + 8
            if ($id -eq 'fmt ' -and $len -ge 16) {
                $afmt = $br.ReadUInt16()
                $ch = $br.ReadUInt16()
                $rate = $br.ReadUInt32()
                $byteRate = [long]$br.ReadUInt32()
                $null = $br.ReadUInt16()
                $bits = $br.ReadUInt16()
                $fmtOk = (($afmt -eq 1) -or ($afmt -eq 3)) -and ($ch -gt 0) -and ($rate -gt 0) -and ($bits -gt 0) -and ($byteRate -gt 0)
                $fmtText = "WAV PCM $rate Hz $ch ch $bits-bit"
            }
            if ($id -eq 'data') {
                $dataLen = $len
                $dataStart = $body
                break
            }
            $pos = $body + $len + ($len % 2)
        }

        if ($null -eq $dataLen) { return New-Result $false $fmtText 'no data chunk' $null }
        if (-not $fmtOk) { return New-Result $false $fmtText 'fmt chunk missing or unusable' $null }

        $available = $size - $dataStart
        $riffNote = ''
        if ([math]::Abs(($size - 8) - $riffSize) -gt 1) { $riffNote = 'RIFF size field not updated' }

        if ($dataLen -eq 0) {
            $secs = [double]$available / [double]$byteRate
            return New-Result $false $fmtText 'data length is 0 in header (recording was not finished when written)' $secs
        }
        if ($dataLen -gt $available) {
            $secs = [double]$available / [double]$byteRate
            return New-Result $false $fmtText ("truncated: header says {0} bytes of audio, file has {1}" -f $dataLen, $available) $secs
        }

        $secs = [double]$dataLen / [double]$byteRate
        return New-Result $true $fmtText $riffNote $secs
    } finally {
        $br.Dispose()
        $fs.Dispose()
    }
}

function Test-Mp4([string]$path, [long]$size) {
    $fs = [System.IO.File]::OpenRead($path)
    $br = New-Object System.IO.BinaryReader($fs)
    try {
        $seen = @{}
        $overrun = $false
        $pos = [long]0
        while ($pos + 8 -le $size) {
            $fs.Position = $pos
            $boxSize = Get-BE ($br.ReadBytes(4))
            $type = Read-Ascii $br 4
            $hdr = 8
            if ($boxSize -eq 1) {
                $boxSize = Get-BE ($br.ReadBytes(8))
                $hdr = 16
            } elseif ($boxSize -eq 0) {
                $boxSize = $size - $pos
            }
            if ($boxSize -lt $hdr) { break }
            $seen[$type] = $true
            if ($pos + $boxSize -gt $size) { $overrun = $true; break }
            $pos += $boxSize
        }

        $format = 'M4A (AAC)'
        if (-not $seen.ContainsKey('ftyp')) { return New-Result $false $format 'not an MP4/M4A file (no ftyp box)' $null }
        if ($overrun) { return New-Result $false $format 'truncated: a box runs past the end of the file' $null }
        if (-not $seen.ContainsKey('moov')) { return New-Result $false $format 'no moov box: file was cut off before it was finished' $null }
        if (-not $seen.ContainsKey('mdat')) { return New-Result $false $format 'no mdat box (no audio data)' $null }
        return New-Result $true $format '' $null
    } finally {
        $br.Dispose()
        $fs.Dispose()
    }
}

function Test-AudioFile([string]$path, [long]$size) {
    $ext = [System.IO.Path]::GetExtension($path).ToLowerInvariant()
    $label = $ext.TrimStart('.').ToUpperInvariant()
    if ($size -le $minBytes) { return New-Result $false $label 'under 1 KB' $null }
    try {
        if ($ext -eq '.wav') { return Test-Wav $path $size }
        if ($ext -eq '.m4a') { return Test-Mp4 $path $size }
        if ($ext -eq '.aac') { return New-Result $true 'AAC (size check only)' '' $null }
        return New-Result $false $label 'unknown file type' $null
    } catch {
        return New-Result $false $label ("could not read: " + $_.Exception.Message) $null
    }
}

function Format-Duration($seconds) {
    if ($null -eq $seconds) { return '' }
    $s = [int][math]::Round([double]$seconds)
    return ("{0}:{1:00}" -f [int][math]::Floor($s / 60), ($s % 60))
}

function YesNo([bool]$b) { if ($b) { return 'yes' } else { return 'no' } }

$zipFiles = @(Get-ChildItem -LiteralPath $BackupDir -Filter 'lucid*.zip' -File | Sort-Object LastWriteTime -Descending)
if ($zipFiles.Count -eq 0) { throw "No lucid*.zip files in $BackupDir" }
New-Item -ItemType Directory -Force -Path $RescueDir | Out-Null

$report = New-Object System.Collections.Generic.List[object]
$totalFiles = 0
$totalValid = 0
$summaryLines = New-Object System.Collections.Generic.List[string]

foreach ($zf in $zipFiles) {
    $zipName = [System.IO.Path]::GetFileNameWithoutExtension($zf.Name)
    $outDir = Join-Path $RescueDir $zipName
    Write-Host ("== {0} ({1} MB)" -f $zf.Name, [math]::Round($zf.Length / 1MB, 1))

    try {
        New-Item -ItemType Directory -Force -Path $outDir | Out-Null

        # 1. Stream data.json and audio/* out of the zip (zip opened read-only).
        $archive = [System.IO.Compression.ZipFile]::OpenRead($zf.FullName)
        try {
            $dataEntry = $archive.GetEntry('data.json')
            if ($null -eq $dataEntry) { throw "no data.json in $($zf.Name)" }
            $dataPath = Join-Path $outDir 'data.json'
            Copy-ZipEntry $dataEntry $dataPath

            $audioEntries = @($archive.Entries | Where-Object { $_.FullName -like 'audio/?*' })
            foreach ($e in $audioEntries) {
                $dest = Join-Path $outDir ([System.IO.Path]::GetFileName($e.FullName))
                $existing = $null
                if (Test-Path -LiteralPath $dest) { $existing = Get-Item -LiteralPath $dest }
                if ($null -eq $existing -or $existing.Length -ne $e.Length) {
                    Copy-ZipEntry $e $dest
                }
            }
        } finally {
            $archive.Dispose()
        }

        # 2. Parse data.json (old app export: bare list = v1, or map with entries/categories/commands).
        $jsonText = [System.IO.File]::ReadAllText($dataPath, $utf8)
        $json = ConvertFrom-Json -InputObject $jsonText
        $entries = @()
        if ($json -is [System.Array]) {
            $entries = @($json)
        } elseif ($json.entries) {
            $entries = @($json.entries)
        }

        $audioSeconds = @{}     # audio file name -> stored durationSeconds
        $entryRows = New-Object System.Collections.Generic.List[object]
        $referenced = @{}       # audio file names referenced by an entry
        foreach ($e in $entries) {
            $title = [string]$e.title
            if ([string]::IsNullOrWhiteSpace($title)) { $title = '(no title)' }
            $dur = $null
            if ($null -ne $e.durationSeconds) { $dur = [double]$e.durationSeconds }
            $ts = $null
            try { $ts = [DateTime]::Parse([string]$e.timestamp, $inv) } catch { $ts = $null }
            $when = ''
            if ($null -ne $ts) { $when = $ts.ToString('yyyy-MM-dd HH:mm', $inv) }
            $sortKey = [DateTime]::MinValue
            if ($null -ne $ts) { $sortKey = $ts }
            $audioName = ''
            if ($e.audioPath) { $audioName = [System.IO.Path]::GetFileName([string]$e.audioPath) }
            if ($audioName -ne '') {
                $referenced[$audioName] = $true
                if ($null -ne $dur) { $audioSeconds[$audioName] = $dur }
            }
            $entryRows.Add([pscustomobject]@{
                Sort = $sortKey
                When = $when
                Title = $title
                Duration = $dur
                Audio = $audioName
                TextChars = ([string]$e.content).Length
            })
        }

        # 3. Check every extracted audio file.
        $files = @(Get-ChildItem -LiteralPath $outDir -File | Where-Object { $_.Name -ne 'data.json' -and $_.Name -ne 'recordings.csv' } | Sort-Object Name)
        $checks = @{}
        $zipValid = 0
        foreach ($f in $files) {
            $res = Test-AudioFile $f.FullName $f.Length
            if ($res.Valid -and $null -ne $res.Seconds -and $audioSeconds.ContainsKey($f.Name)) {
                $stored = [double]$audioSeconds[$f.Name]
                if ([math]::Abs([double]$res.Seconds - $stored) -gt 2) {
                    $note = ("length {0} s, entry says {1} s" -f [math]::Round([double]$res.Seconds, 1), [math]::Round($stored, 1))
                    if ($res.Reason -ne '') { $res.Reason = $res.Reason + '; ' + $note } else { $res.Reason = $note }
                }
            }
            $checks[$f.Name] = $res
            if ($res.Valid) { $zipValid++ }
            $report.Add([pscustomobject]@{
                Zip = $zipName
                File = $f.Name
                Size = $f.Length
                Format = $res.Format
                Valid = (YesNo $res.Valid)
                Reason = $res.Reason
            })
        }

        # 4. recordings.csv: one row per entry, newest first.
        $recRows = New-Object System.Collections.Generic.List[object]
        $missingCount = 0
        $noAudioCount = 0
        foreach ($r in ($entryRows | Sort-Object -Property @{ Expression = { $_.Sort }; Descending = $true })) {
            $valid = 'no'
            $reason = ''
            if ($r.Audio -eq '') {
                $reason = 'no audio file in entry'
                $noAudioCount++
            } elseif ($checks.ContainsKey($r.Audio)) {
                $c = $checks[$r.Audio]
                $valid = YesNo $c.Valid
                $reason = $c.Reason
            } else {
                $reason = 'audio file not in zip'
                $missingCount++
            }
            $recRows.Add([pscustomobject]@{
                date = $r.When
                title = $r.Title
                duration = (Format-Duration $r.Duration)
                audio_file = $r.Audio
                valid = $valid
                text_chars = $r.TextChars
                reason = $reason
            })
        }
        $recRows | Export-Csv -LiteralPath (Join-Path $outDir 'recordings.csv') -Delimiter ';' -Encoding UTF8 -NoTypeInformation

        # 5. Orphans: audio in the zip that no entry references.
        $orphans = @($files | Where-Object { -not $referenced.ContainsKey($_.Name) }).Count

        $totalFiles += $files.Count
        $totalValid += $zipValid
        $summaryLines.Add(("{0}: entries={1} audio_files={2} valid={3} broken={4} entries_without_audio={5} entries_audio_missing={6} orphan_audio={7}" -f `
            $zf.Name, $entryRows.Count, $files.Count, $zipValid, ($files.Count - $zipValid), $noAudioCount, $missingCount, $orphans))
    } catch {
        Write-Host ("ERROR in {0}: {1}" -f $zf.Name, $_.Exception.Message) -ForegroundColor Red
        $summaryLines.Add(("{0}: FAILED ({1})" -f $zf.Name, $_.Exception.Message))
    }
}

if ($report.Count -gt 0) {
    $report | Export-Csv -LiteralPath (Join-Path $RescueDir 'report.csv') -Delimiter ';' -Encoding UTF8 -NoTypeInformation
}

foreach ($line in $summaryLines) { Write-Host $line }
Write-Host ("SUMMARY total={0} valid={1} broken={2}" -f $totalFiles, $totalValid, ($totalFiles - $totalValid))
Write-Host ("Output: {0}" -f $RescueDir)
