# build_windows.ps1 -- build SWAT+ (this branch, or the unchanged 62.0.1) with gfortran (MinGW/WinLibs) on Windows.
#
# Usage (PowerShell, from anywhere):
#   powershell -ExecutionPolicy Bypass -File build_windows.ps1 -SwatDir "C:\path\to\swatplus"
#
# What it does
#   1. checks the folder is the SWAT+ source (has CMakeLists.txt) and the patch is applied
#   2. finds gfortran, make and cmake (also looks next to gfortran: WinLibs ships cmake there)
#   3. if cmake is missing, offers to install it with winget (needs your OK)
#   4. configures and builds (Release); retries once for Fortran module order
# Nothing is uploaded anywhere; it only reads/writes inside -SwatDir.

param(
    [Parameter(Mandatory = $true)][string]$SwatDir,
    [ValidateSet("Release", "Debug")][string]$BuildType = "Release",
    [switch]$KeepUnderflowTrap      # default: stop on invalid/zero/overflow, NOT on harmless underflow
)

$ErrorActionPreference = "Stop"
function Say($msg, $color = "Cyan") { Write-Host $msg -ForegroundColor $color }

# version 4 (build-Release / build-Debug folders; underflow trap off by default)
# ---- 1. source folder -------------------------------------------------------
$SwatDir = (Resolve-Path $SwatDir).Path
if (-not (Test-Path (Join-Path $SwatDir "CMakeLists.txt"))) {
    Say "ERROR: $SwatDir has no CMakeLists.txt. Point -SwatDir at the 'swatplus' folder you cloned." Red
    exit 1
}
if (-not (Test-Path (Join-Path $SwatDir "src\paddy_wallo_module.f90"))) {
    Say "Note: src\paddy_wallo_module.f90 not found - this is the unchanged SWAT+ (fine for the 62.0.1 reference build)" Yellow
}
Say "SWAT+ source : $SwatDir"

# ---- 2. tools ---------------------------------------------------------------
function Find-Tool($name) {
    $c = Get-Command $name -ErrorAction SilentlyContinue
    if ($c) { return $c.Source }
    return $null
}

$gfortran = Find-Tool "gfortran"
if (-not $gfortran) { Say "ERROR: gfortran not found on PATH." Red; exit 1 }
$gfBin = Split-Path $gfortran
Say "gfortran     : $gfortran"

$make = Find-Tool "mingw32-make"
if (-not $make -and (Test-Path (Join-Path $gfBin "mingw32-make.exe"))) { $make = Join-Path $gfBin "mingw32-make.exe" }
if (-not $make) { Say "ERROR: mingw32-make not found (it normally sits next to gfortran in $gfBin)." Red; exit 1 }
Say "make         : $make"

$cmake = Find-Tool "cmake"
if (-not $cmake) {
    foreach ($p in @((Join-Path $gfBin "cmake.exe"),
                     "C:\Program Files\CMake\bin\cmake.exe",
                     "C:\Program Files (x86)\CMake\bin\cmake.exe")) {
        if (Test-Path $p) { $cmake = $p; break }
    }
}
if (-not $cmake) {
    Say "cmake was not found." Yellow
    $winget = Find-Tool "winget"
    if ($winget) {
        $ans = Read-Host "Install CMake now with 'winget install Kitware.CMake'? (y/n)"
        if ($ans -eq "y") {
            winget install --id Kitware.CMake -e --accept-source-agreements --accept-package-agreements
            $p = "C:\Program Files\CMake\bin\cmake.exe"
            if (Test-Path $p) { $cmake = $p }
        }
    }
    if (-not $cmake) {
        Say "Install CMake 3.22 or newer from https://cmake.org/download/ (Windows x64 Installer," Yellow
        Say "tick 'Add CMake to the system PATH'), open a NEW PowerShell window, and run this script again." Yellow
        exit 1
    }
}
Say "cmake        : $cmake"
& $cmake --version | Select-Object -First 1

# make sure cmake can see gfortran and make
$env:PATH = "$gfBin;$(Split-Path $cmake);$env:PATH"

# ---- 2b. floating-point traps -----------------------------------------------
# 62.0.1 stops on UNDERFLOW (a number too small to store, e.g. exp(-18) * 1e-4). That is
# harmless - the value just becomes ~0 - but original 62.0.1 code hits it in
# aqu_1d_control and wq_semianalyt (Osu_1hru). Invalid, divide-by-zero and overflow
# (real errors) still stop the run. Only this local CMakeLists.txt is changed; the
# original is kept as CMakeLists.txt.orig.
$cml = Join-Path $SwatDir "CMakeLists.txt"
$txt = Get-Content $cml -Raw
if ($KeepUnderflowTrap) {
    if (Test-Path "$cml.orig") { Copy-Item "$cml.orig" $cml -Force; Say "FP traps: original (incl. underflow)" Yellow }
} elseif ($txt -match "overflow,underflow") {
    if (-not (Test-Path "$cml.orig")) { Copy-Item $cml "$cml.orig" }
    $txt.Replace("-ffpe-trap=invalid,zero,overflow,underflow", "-ffpe-trap=invalid,zero,overflow") | Set-Content $cml -NoNewline
    Say "FP traps: invalid,zero,overflow (underflow trap removed)" Yellow
} else {
    Say "FP traps: invalid,zero,overflow (underflow trap already removed)" Yellow
}

# ---- 3. configure -----------------------------------------------------------
$build = Join-Path $SwatDir ("build-" + $BuildType)   # separate folder per build type
Say "`nConfiguring ($BuildType) in $build ..."
& $cmake -S $SwatDir -B $build -G "MinGW Makefiles" `
    "-DCMAKE_Fortran_COMPILER=$gfortran" `
    "-DCMAKE_MAKE_PROGRAM=$make" `
    "-DCMAKE_BUILD_TYPE=$BuildType"
if ($LASTEXITCODE -ne 0) { Say "Configure failed - copy the red lines above and send them." Red; exit 1 }

# ---- 4. build (retry once: Fortran module order) ----------------------------
Say "`nBuilding ..."
& $cmake --build $build
if ($LASTEXITCODE -ne 0) {
    Say "First build pass failed - retrying once (Fortran module order) ..." Yellow
    & $cmake --build $build
    if ($LASTEXITCODE -ne 0) {
        Say "Build failed. Send the first 'Error' block above (about 20 lines)." Red
        exit 1
    }
}

$suffix = @{ Release = "-Rel"; Debug = "-Dbg" }[$BuildType]
$exe = Get-ChildItem $build -Filter "swatplus*$suffix.exe" | Select-Object -First 1
if (-not $exe) { Say "No swatplus*$suffix.exe: the build type was not applied. Check the line 'Build Type' above." Red; exit 1 }
if ($exe) { Say "`nDONE ($BuildType): $($exe.FullName)" Green; Say "Use it with:  `$NEW = `"$($exe.FullName)`"" Green } else { Say "Build finished but no swatplus*.exe found in $build" Yellow }
