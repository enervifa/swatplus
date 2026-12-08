# run_tests.ps1 -- run every paddy-wallo test on Windows and write results + figures into paddy_wallo\.
#
#   powershell -ExecutionPolicy Bypass -File paddy_wallo\tests\run_tests.ps1
#   powershell -ExecutionPolicy Bypass -File paddy_wallo\tests\run_tests.ps1 -ExeOld "C:\...\swatplus-62.0.1-...-Rel.exe"
#
# ExeNew : this branch's program (default: the exe in <repo>\build-Release, made by paddy_wallo\build_windows.ps1)
# ExeOld : unchanged SWAT+ 62.0.1. If not given, it is built once from tag 62.0.1 in <repo>_62.0.1
#          (a git worktree next to this clone; nothing in this clone changes).
# Work   : where the model runs go (outside OneDrive; a few hundred MB).
#
# Tests (only models shipped with SWAT+ in refdata\):
#   A  compare_versions.py       Osu_1hru (and Ames_sub1 with -WithAmes), water allocation off: v0.13 == 62.0.1
#   B  shared_reservoir_test.py  paddy + upland crop from one reservoir, 62.0.1 vs v0.13
#   D  (same script)             the same HRUs from a reservoir AND a well (backup / fixed shares)
#   C  paddy_wallo_scenarios.py  one paddy, unlimited / aquifer / capped source, both designs
# Results: paddy_wallo\tests\results\A, B, C (check.txt, tables, figures, one small folder per run)
# Figures used by the READMEs are also copied to paddy_wallo\figures\

param(
    [string]$ExeNew = "",
    [string]$ExeOld = "",
    [string]$Work = "C:\GitHub\paddy_wallo_test_runs",
    [switch]$WithAmes          # also Ames_sub1 (12 HRUs, 46 years): ~5 min and ~20 GB of temporary disk
)
$ErrorActionPreference = "Stop"
function Say($m, $c = "Cyan") { Write-Host $m -ForegroundColor $c }
$utf8 = New-Object System.Text.UTF8Encoding($false)

$tests = $PSScriptRoot
$pw = Split-Path $tests -Parent
$repo = Split-Path $pw -Parent
$ref = Join-Path $repo "refdata"
$results = Join-Path $tests "results"
$figs = Join-Path $pw "figures"
New-Item -ItemType Directory -Force -Path $results, $figs, $Work | Out-Null

$py = (Get-Command python -ErrorAction SilentlyContinue).Source
if (-not $py) { Say "python not found on PATH" Red; exit 1 }
& $py -c "import matplotlib" 2>$null
if ($LASTEXITCODE -ne 0) { Say "matplotlib missing: run  python -m pip install matplotlib" Red; exit 1 }

# ---- programs ------------------------------------------------------------------------------------
if (-not $ExeNew) {
    # newest exe (the folder can hold older builds, e.g. v0.12 next to v0.13)
    $e = Get-ChildItem (Join-Path $repo "build-Release") -Filter "swatplus*-Rel.exe" -ErrorAction SilentlyContinue |
         Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if (-not $e) { Say "No exe in $repo\build-Release: build first with paddy_wallo\build_windows.ps1 -SwatDir `"$repo`"" Red; exit 1 }
    $ExeNew = $e.FullName
}
if (-not $ExeOld) {
    $old = "$repo" + "_62.0.1"
    if (-not (Test-Path $old)) {
        Say "Building unchanged SWAT+ 62.0.1 once in $old (git worktree of tag 62.0.1) ..."
        & git -C $repo fetch --quiet upstream --tags 2>$null
        & git -C $repo worktree add --detach $old 62.0.1
        if ($LASTEXITCODE -ne 0) { Say "Could not check out tag 62.0.1 - give -ExeOld instead" Red; exit 1 }
    }
    $e = Get-ChildItem (Join-Path $old "build-Release") -Filter "swatplus*-Rel.exe" -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $e) {
        & powershell -ExecutionPolicy Bypass -File (Join-Path $pw "build_windows.ps1") -SwatDir $old
        $e = Get-ChildItem (Join-Path $old "build-Release") -Filter "swatplus*-Rel.exe" -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $e) { Say "62.0.1 build failed - give -ExeOld instead" Red; exit 1 }
    }
    $ExeOld = $e.FullName
}
Say "v0.13  : $ExeNew"
Say "62.0.1 : $ExeOld"
Say "runs in: $Work`n"

# copy the programs next to the runs (paths with spaces/brackets in OneDrive are then no problem)
$new = Join-Path $Work "swatplus_v013.exe"; Copy-Item $ExeNew $new -Force
$oldx = Join-Path $Work "swatplus_62.0.1.exe"; Copy-Item $ExeOld $oldx -Force

function Run-Py($log, [string[]]$pyArgs) {
    Say ("python " + ($pyArgs -join " "))
    $ErrorActionPreference = "Continue"
    $out = & $py @pyArgs 2>&1 | ForEach-Object { "$_" }
    $rc = $LASTEXITCODE
    $ErrorActionPreference = "Stop"
    $out | ForEach-Object { Write-Host "  $_" }
    if ($log) {
        $head = @("# $(Get-Date -Format 'yyyy-MM-dd HH:mm')  v0.13: $(Split-Path $ExeNew -Leaf)  62.0.1: $(Split-Path $ExeOld -Leaf)", "")
        [IO.File]::WriteAllLines($log, [string[]]($head + $out), $utf8)
    }
    return $rc
}

$fail = 0
Get-ChildItem $results -File -ErrorAction SilentlyContinue | Remove-Item -Force   # old flat layout
$rA, $rB, $rC = (Join-Path $results "A"), (Join-Path $results "B"), (Join-Path $results "C")
New-Item -ItemType Directory -Force -Path $rA, $rB, $rC | Out-Null

# ---- A: versions identical with water allocation off ----------------------------------------------
$models = @("--model", (Join-Path $ref "Osu_1hru"), "--clean", "--save", $rA)
if ($WithAmes) {
    $free = [math]::Round((Get-PSDrive ($Work.Substring(0, 1))).Free / 1GB, 1)
    if ($free -lt 25) { Say "Only $free GB free on $($Work.Substring(0, 2)): Ames_sub1 needs ~20 GB while it runs - skipped" Yellow }
    else { $models += @("--model", (Join-Path $ref "Ames_sub1")) }
}
Say "`n=== A. v0.13 vs 62.0.1, water allocation off" Yellow
$fail += [int]((Run-Py (Join-Path $rA "check.txt") (@((Join-Path $tests "compare_versions.py"),
          "--exe-a", $oldx, "--exe-b", $new, "--work", (Join-Path $Work "A")) + $models)) -ne 0)

# ---- B: paddy + upland crop from one reservoir ----------------------------------------------------
Say "`n=== B. paddy + upland crop from one reservoir" Yellow
$B = Join-Path $Work "B"; $sr = Join-Path $tests "shared_reservoir_test.py"
Run-Py $null @($sr, "build", "--ref", (Join-Path $ref "Osu_1hru"), "--out", $B) | Out-Null
Run-Py $null @($sr, "run", "--out", $B, "--exe-new", $new, "--exe-old", $oldx) | Out-Null
$fail += [int]((Run-Py (Join-Path $rB "check.txt") @($sr, "check", "--out", $B)) -ne 0)
Copy-Item (Join-Path $B "shared_reservoir_summary.csv") $rB -Force
Run-Py $null @($sr, "save", "--out", $B, "--dest", $rB) | Out-Null
Run-Py $null @($sr, "plot", "--out", $B, "--fig", $rB) | Out-Null
Copy-Item (Join-Path $rB "shared_reservoir.png"), (Join-Path $rB "two_sources.png") $figs -Force

# ---- C: one paddy, every source type -------------------------------------------------------------
Say "`n=== C. one paddy, every source type" Yellow
$C = Join-Path $Work "C"; $sc = Join-Path $tests "paddy_wallo_scenarios.py"
Run-Py $null @($sc, "build", "--ref", (Join-Path $ref "Osu_1hru"), "--out", $C) | Out-Null
Run-Py $null @($sc, "run", "--out", $C, "--exe-new", $new, "--exe-old", $oldx) | Out-Null
$fail += [int]((Run-Py (Join-Path $rC "check.txt") @($sc, "check", "--out", $C)) -ne 0)
Run-Py $null @($sc, "save", "--out", $C, "--dest", $rC) | Out-Null
Run-Py $null @($sc, "plot", "--out", $C, "--fig", $rC) | Out-Null
Copy-Item (Join-Path $rC "osu_cumulative_irrigation.png"), (Join-Path $rC "osu_source_and_cap.png") $figs -Force
Copy-Item (Join-Path $rA "Osu_1hru_62.0.1_vs_v0.13.png") $figs -Force

Say ""
if ($fail) { Say "$fail test group(s) FAILED - see paddy_wallo\tests\results\" Red } else { Say "All tests passed." Green }
Say "Results: $results"
Say "Figures: $figs"
Say "Check them first. To publish:  git -C `"$repo`" add paddy_wallo; git -C `"$repo`" commit -m `"Add paddy-wallo test results`"; git -C `"$repo`" push"
exit $fail
