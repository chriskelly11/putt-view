<#
.SYNOPSIS
  Self-test for Verify-PuttSession.ps1 using a synthetic export (no real footage).
  Builds a valid fixture, expects PASS; then applies tampering and expects FAIL each time.
  powershell -ExecutionPolicy Bypass -File tools\Test-VerifyPuttSession.ps1
#>
$ErrorActionPreference = 'Stop'
$verifier = Join-Path $PSScriptRoot 'Verify-PuttSession.ps1'
$work = Join-Path ([System.IO.Path]::GetTempPath()) ("PuttVerifyTest-" + [guid]::NewGuid().ToString('N'))
$utf8 = New-Object System.Text.UTF8Encoding($false)

function Write-Text([string]$path, [string]$text) {
    $dir = Split-Path $path -Parent
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [System.IO.File]::WriteAllText($path, $text, $utf8)
}

function New-Fixture([string]$dir) {
    $inv = [System.Globalization.CultureInfo]::InvariantCulture
    Write-Text "$dir\segments\seg-00001.mov" ('x' * 64)   # stand-in bytes; decode check is optional
    $frames = @('clip_id,attempt_id,source_index,pts_s,pts_value,timescale,segment_id,segment_file,segment_frame_index,segment_time_s,gap_before_s,dropped_before,analyzed,ball_x_px,ball_y_px,ball_diameter_px,candidates,crop')
    for ($i = 0; $i -lt 60; $i++) {
        $v = 1000000000 + $i * 16666667
        $pts = ($v / 1000000000.0).ToString('F6', $inv)
        $frames += "A1,1,$i,$pts,$v,1000000000,1,segments/seg-00001.mov,$i,0,,0,1,100.00,200.00,20.00,1,none"
    }
    $first = (1.0).ToString('F6', $inv)
    $last = ((1000000000 + 59 * 16666667) / 1000000000.0).ToString('F6', $inv)
    $events = 'clip_id,attempt_id,kind,outcome,reason,intended_block,estimated_onset_s,first_motion_s,confirmation_s,decision_latency_s,count_corrections,desired_start_s,desired_end_s,available_start_s,available_end_s,segment_files,status,failure_reason,missing_pre_s,missing_post_s,impact_window_ok,impact_gaps,frames' + "`n" +
              "A1,1,confirmed,confirmed,forward,slow,1.400000,1.420000,1.550000,0.150000,,0.000000,3.400000,$first,$last,segments/seg-00001.mov,saved,,0.0000,0.0000,1,0,60`n"
    Write-Text "$dir\frames.csv" (($frames -join "`n") + "`n")
    Write-Text "$dir\events.csv" $events
    Write-Text "$dir\references.csv" ("attempt_id,clip_id,mevo_launch_speed,mevo_speed_unit,mevo_launch_direction,mevo_direction_unit,mevo_distance,mevo_distance_unit,mevo_no_read,tape_offset,tape_offset_unit,notes`n1,A1,,,,,,,,,,`n")
    Write-Text "$dir\README.txt" "synthetic fixture`n"
    Write-Text "$dir\ledger.csv" "kind,attempt_id,wall_time,estimated_onset_s,confirmation_s,reason`nauto,1,0,1.4,1.55,`n"
    $manifest = @"
{
  "schemaVersion": 1,
  "counts": { "ledgerCount": 1, "auto": 1, "manualAdds": 0, "manualRemoves": 0, "clips": { "saved": 1 } },
  "segments": [ { "id": 1, "file": "segments/seg-00001.mov", "firstPTS": 1.0, "frames": 60, "status": "finalized", "bytes": 64 } ],
  "files": [
    { "path": "events.csv", "kind": "text" }, { "path": "frames.csv", "kind": "text" },
    { "path": "references.csv", "kind": "text" }, { "path": "README.txt", "kind": "text" },
    { "path": "ledger.csv", "kind": "text" }, { "path": "segments/seg-00001.mov", "bytes": 64, "kind": "video" }
  ],
  "session": { "sessionID": "TEST", "appVersion": "0.3.0 (3)", "deviceModelIdentifier": "synthetic",
               "camera": { "width": 1920, "height": 1080, "requestedFPS": 60, "deliveredFPS": 59.9, "codec": "h264" } }
}
"@
    Write-Text "$dir\manifest.json" $manifest
}

function Invoke-Verify([string]$p) {
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $verifier -Path $p 2>&1
    $ErrorActionPreference = $prev
    return @{ Code = $LASTEXITCODE; Out = ($out -join "`n") }
}

$results = @()
function Check([string]$name, [scriptblock]$tamper, [int]$expect, [string]$mustContain) {
    $d = Join-Path $work $name
    New-Fixture $d
    if ($tamper) { & $tamper $d }
    $r = Invoke-Verify $d
    $ok = ($r.Code -eq $expect) -and (-not $mustContain -or $r.Out.Contains($mustContain))
    $script:results += [pscustomobject]@{ Case = $name; Expected = $expect; Exit = $r.Code; Pass = $ok }
    if (-not $ok) { Write-Output "---- $name output ----`n$($r.Out)" }
}

try {
    Check 'valid-folder' $null 0 'RESULT: PASS'
    Check 'valid-zip' { param($d) Compress-Archive -Path "$d\*" -DestinationPath "$d.zip"; Remove-Item $d -Recurse -Force; Rename-Item "$d.zip" (Split-Path $d -Leaf) } 0 'RESULT: PASS'
    Check 'missing-segment' { param($d) Remove-Item "$d\segments\seg-00001.mov" } 1 'missing segment'
    Check 'timescale-tamper' { param($d) $t = [IO.File]::ReadAllText("$d\frames.csv"); [IO.File]::WriteAllText("$d\frames.csv", $t.Replace(',1000000000,1,', ',600,1,')) } 1 'pts_value/timescale'
    Check 'swapped-frames' { param($d) $l = [IO.File]::ReadAllLines("$d\frames.csv"); $x = $l[5]; $l[5] = $l[6]; $l[6] = $x; [IO.File]::WriteAllLines("$d\frames.csv", $l) } 1 'not increasing'
    Check 'frame-count-mismatch' { param($d) $l = [IO.File]::ReadAllLines("$d\frames.csv"); [IO.File]::WriteAllLines("$d\frames.csv", $l[0..58]) } 1 'events says 60'
    Check 'duplicate-clip' { param($d) $l = [IO.File]::ReadAllLines("$d\events.csv"); [IO.File]::WriteAllLines("$d\events.csv", @($l[0], $l[1], $l[1])) } 1 'duplicate clip_id'
    Check 'unknown-reference' { param($d) Add-Content "$d\references.csv" '2,A9,,,,,,,,,,' } 1 'unknown clip A9'
    Check 'missing-manifest' { param($d) Remove-Item "$d\manifest.json" } 1 'missing manifest.json'
}
finally {
    Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
}
$results | Format-Table -AutoSize | Out-String | Write-Output
$failed = @($results | Where-Object { -not $_.Pass }).Count
if ($failed -gt 0) { Write-Output "SELF-TEST: FAIL ($failed case(s))"; exit 1 } else { Write-Output "SELF-TEST: PASS ($($results.Count) cases)"; exit 0 }
