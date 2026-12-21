<#
.SYNOPSIS
  Checks a Putt Counter research export (ZIP or extracted folder) on Windows.

.DESCRIPTION
  Mirrors PuttCore's SessionExportVerifier: required files, manifest schema and inventory,
  unique clip/attempt IDs, frame counts, pts_s = pts_value / timescale, strictly increasing
  timestamps, clip range vs first/last frame, missing segment files, references pairing.
  With -Decode and ffprobe on PATH, each segment is decoded and its frame count compared with
  the manifest. Works in Windows PowerShell 5.1 and PowerShell 7. Reads only; changes nothing.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File tools\Verify-PuttSession.ps1 -Path "$env:USERPROFILE\Downloads\PuttSession-20261221-101500.zip"

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File tools\Verify-PuttSession.ps1 -Path .\PuttSession-folder -Decode
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Path,
    [switch]$Decode
)

$ErrorActionPreference = 'Stop'
$errors = New-Object System.Collections.Generic.List[string]
$warnings = New-Object System.Collections.Generic.List[string]
$inv = [System.Globalization.CultureInfo]::InvariantCulture

function Read-Csv([string]$file) {
    # Plain comma split (the app never writes quoted fields; commas in text become ';').
    if (-not (Test-Path -LiteralPath $file)) { return @() }
    $lines = @(Get-Content -LiteralPath $file -Encoding UTF8 | Where-Object { $_ -ne '' })
    if ($lines.Count -lt 1) { return @() }
    $header = $lines[0].Split(',')
    $rows = @()
    for ($i = 1; $i -lt $lines.Count; $i++) {
        $cols = $lines[$i].Split(',')
        $row = @{}
        for ($k = 0; $k -lt $header.Count; $k++) { $row[$header[$k]] = $(if ($k -lt $cols.Count) { $cols[$k] } else { '' }) }
        $rows += , $row
    }
    return $rows
}

function Get-Num([string]$s) {
    $v = 0.0
    if ([double]::TryParse($s, [System.Globalization.NumberStyles]::Float, $inv, [ref]$v)) { return $v }
    return $null
}

# --- Locate the export -------------------------------------------------------
$temp = $null
$item = Get-Item -LiteralPath $Path
if (-not $item.PSIsContainer) {
    $temp = Join-Path ([System.IO.Path]::GetTempPath()) ("PuttVerify-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $temp | Out-Null
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [System.IO.Compression.ZipFile]::ExtractToDirectory($item.FullName, $temp)
    $root = $temp
} else {
    $root = $item.FullName
}
# The ZIP may contain one top folder.
if (-not (Test-Path -LiteralPath (Join-Path $root 'manifest.json'))) {
    $sub = @(Get-ChildItem -LiteralPath $root -Directory | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'manifest.json') })
    if ($sub.Count -eq 1) { $root = $sub[0].FullName }
}

try {
    $present = @{}
    Get-ChildItem -LiteralPath $root -Recurse -File | ForEach-Object {
        $rel = $_.FullName.Substring($root.Length).TrimStart('\', '/').Replace('\', '/')
        $present[$rel] = $_.Length
    }

    foreach ($name in 'manifest.json', 'events.csv', 'frames.csv', 'references.csv', 'README.txt') {
        if (-not $present.ContainsKey($name)) { $errors.Add("missing $name") }
    }

    $manifest = $null
    try { $manifest = Get-Content -LiteralPath (Join-Path $root 'manifest.json') -Raw -Encoding UTF8 | ConvertFrom-Json }
    catch { $errors.Add('manifest.json unreadable') }

    if ($manifest) {
        if ($manifest.schemaVersion -ne 1) { $errors.Add("unexpected schemaVersion $($manifest.schemaVersion)") }
        foreach ($f in @($manifest.files)) {
            if ($f.path -and $f.path -ne 'manifest.json' -and -not $present.ContainsKey($f.path)) { $errors.Add("listed but missing: $($f.path)") }
            elseif ($f.kind -eq 'video' -and $present.ContainsKey($f.path) -and $f.bytes -and [int64]$present[$f.path] -ne [int64]$f.bytes) {
                $errors.Add("$($f.path): size $($present[$f.path]) differs from manifest $($f.bytes)")
            }
        }
    }

    $events = Read-Csv (Join-Path $root 'events.csv')
    $frames = Read-Csv (Join-Path $root 'frames.csv')
    $refs = Read-Csv (Join-Path $root 'references.csv')

    $clipIDs = @{}
    $attemptSeen = @{}
    foreach ($e in $events) {
        $aid = $e['attempt_id']
        if ($aid) { if ($attemptSeen.ContainsKey($aid)) { $errors.Add("duplicate attempt_id $aid in events.csv") } else { $attemptSeen[$aid] = 1 } }
        $id = $e['clip_id']
        if (-not $id) { continue }
        if ($clipIDs.ContainsKey($id)) { $errors.Add("duplicate clip_id $id") } else { $clipIDs[$id] = 1 }
        foreach ($seg in ($e['segment_files'] -split ';' | Where-Object { $_ })) {
            if (-not $present.ContainsKey($seg)) { $errors.Add("${id}: missing segment $seg") }
        }
    }

    $byClip = @{}
    foreach ($f in $frames) {
        $c = $f['clip_id']
        if (-not $byClip.ContainsKey($c)) { $byClip[$c] = New-Object System.Collections.ArrayList }
        [void]$byClip[$c].Add($f)
    }

    $clipsChecked = 0; $framesChecked = 0; $compromised = 0
    foreach ($e in $events) {
        $id = $e['clip_id']
        if (-not $id) { continue }
        $clipsChecked++
        $fs = $(if ($byClip.ContainsKey($id)) { $byClip[$id] } else { @() })
        if ("$($fs.Count)" -ne $e['frames']) { $errors.Add("${id}: frames.csv has $($fs.Count) rows, events says $($e['frames'])") }
        $prev = $null
        foreach ($f in $fs) {
            $framesChecked++
            $pts = Get-Num $f['pts_s']; $val = Get-Num $f['pts_value']; $ts = Get-Num $f['timescale']
            if ($null -eq $pts -or $null -eq $val -or $null -eq $ts -or $ts -le 0) {
                $errors.Add("${id}: unreadable timestamp at source $($f['source_index'])"); continue
            }
            if ([math]::Abs($val / $ts - $pts) -gt 1e-5) { $errors.Add("${id}: pts_s differs from pts_value/timescale at source $($f['source_index'])") }
            if ($null -ne $prev -and $pts -le $prev) { $errors.Add("${id}: timestamps not increasing at source $($f['source_index'])") }
            if ($f['segment_file'] -and -not $present.ContainsKey($f['segment_file'])) { $errors.Add("${id}: frame references missing $($f['segment_file'])") }
            $prev = $pts
        }
        if ($fs.Count -gt 0) {
            $s = Get-Num $e['available_start_s']; $first = Get-Num $fs[0]['pts_s']
            if ($null -ne $s -and $null -ne $first -and [math]::Abs($s - $first) -gt 1e-5) { $errors.Add("${id}: available_start_s does not match first frame") }
            $en = Get-Num $e['available_end_s']; $last = Get-Num $fs[$fs.Count - 1]['pts_s']
            if ($null -ne $en -and $null -ne $last -and [math]::Abs($en - $last) -gt 1e-5) { $errors.Add("${id}: available_end_s does not match last frame") }
        }
        if ($e['status'] -eq 'saved' -and $e['impact_window_ok'] -eq '0' -and $e['kind'] -ne 'manual') {
            $compromised++
            $warnings.Add("${id}: saved but impact window compromised (gaps $($e['impact_gaps']))")
        }
        if ($e['status'] -eq 'incomplete' -or $e['status'] -eq 'failed') {
            $warnings.Add("${id}: $($e['status']) - $($e['failure_reason'])")
        }
    }
    foreach ($r in $refs) {
        if ($r['clip_id'] -and -not $clipIDs.ContainsKey($r['clip_id'])) { $errors.Add("references.csv: unknown clip $($r['clip_id'])") }
    }

    # --- Optional decode -----------------------------------------------------
    $decoded = 'not run'
    if ($Decode) {
        $ffprobe = Get-Command ffprobe -ErrorAction SilentlyContinue
        if (-not $ffprobe) {
            $decoded = 'skipped (ffprobe not on PATH)'
            $warnings.Add('decode check skipped: install ffmpeg and put ffprobe on PATH')
        } elseif ($manifest) {
            $n = 0
            foreach ($s in @($manifest.segments)) {
                if ($s.status -ne 'finalized' -or -not $present.ContainsKey($s.file)) { continue }
                $out = & $ffprobe.Source -v error -count_frames -select_streams v:0 -show_entries stream=nb_read_frames,codec_name -of csv=p=0 (Join-Path $root $s.file) 2>&1
                if ($LASTEXITCODE -ne 0) { $errors.Add("$($s.file): ffprobe could not decode ($out)"); continue }
                $parts = "$out".Trim().Split(',')
                $count = [int]$parts[$parts.Count - 1]
                if ($count -ne [int]$s.frames) { $errors.Add("$($s.file): decoded $count frames, manifest says $($s.frames)") }
                $n++
            }
            $decoded = "$n segment(s) decoded"
        }
    }

    # --- Report --------------------------------------------------------------
    $counts = $(if ($manifest) { $manifest.counts } else { $null })
    Write-Output ("Export:   " + $root)
    if ($manifest -and $manifest.session) {
        $c = $manifest.session.camera
        Write-Output ("Session:  {0}  app {1}  {2}" -f $manifest.session.sessionID, $manifest.session.appVersion, $manifest.session.deviceModelIdentifier)
        if ($c) { Write-Output ("Camera:   {0}x{1} requested {2} fps, delivered {3} fps, {4}" -f $c.width, $c.height, $c.requestedFPS, $c.deliveredFPS, $c.codec) }
    }
    if ($counts) { Write-Output ("Count:    {0} (auto {1}, +{2}, -{3})" -f $counts.ledgerCount, $counts.auto, $counts.manualAdds, $counts.manualRemoves) }
    Write-Output ("Checked:  {0} clip(s), {1} frame(s); impact window compromised in {2}; decode {3}" -f $clipsChecked, $framesChecked, $compromised, $decoded)
    foreach ($w in $warnings) { Write-Output "WARN  $w" }
    foreach ($e in $errors) { Write-Output "ERROR $e" }
    if ($errors.Count -eq 0) { Write-Output 'RESULT: PASS' } else { Write-Output "RESULT: FAIL ($($errors.Count) error(s))" }
}
finally {
    if ($temp) { Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue }
}
if ($errors.Count -gt 0) { exit 1 } else { exit 0 }
