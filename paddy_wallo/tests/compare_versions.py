#!/usr/bin/env python3
"""Run SWAT+ models with two programs and compare every output file.

Used to show that this branch (v0.13) gives exactly the SWAT+ 62.0.1 results when water allocation
is off, on the models shipped with SWAT+ (refdata/Ames_sub1, refdata/Osu_1hru).
Ames_sub1 writes about 10 GB of output per run: use --clean to delete the runs after comparing.

    python compare_versions.py --exe-a <62.0.1 exe> --exe-b <v0.13 exe> --work <folder> \
        --model <swatplus>/refdata/Ames_sub1 --model <swatplus>/refdata/Osu_1hru

Each model is copied to <work>/<model>_a and <work>/<model>_b (inputs only), run, and every *.txt
output is compared line by line. The first line of each output holds the program version and run
date, so it is skipped. Exit code 1 if any file differs or a run fails.
"""
from __future__ import annotations

import argparse
import shutil
import subprocess
import time
import sys
from pathlib import Path

OUTPUT_SUFFIXES = ("_day.txt", "_mon.txt", "_yr.txt", "_aa.txt")


def outputs(d: Path, since: float) -> set[str]:
    """.txt files written by the run (refdata folders also ship reference outputs: judge by time)"""
    return {p.name for p in d.iterdir() if p.suffix == ".txt" and p.stat().st_mtime >= since}


def same_after_first_line(fa: Path, fb: Path) -> bool:
    """compare two files from line 2 on, in 1 MB pieces (outputs can be several GB)"""
    with open(fa, "rb") as a, open(fb, "rb") as b:
        a.readline()
        b.readline()
        while True:
            x, y = a.read(1 << 20), b.read(1 << 20)
            if x != y:
                return False
            if not x:
                return True


def save_model(m: str, da: Path, db: Path, files: list[str], diff: list[str], dest: Path) -> None:
    """for the repository: file-by-file table, run log tails, basin_wb_yr of both runs, one figure"""
    import csv
    dest.mkdir(parents=True, exist_ok=True)
    with open(dest / f"{m}_files.csv", "w", newline="") as fh:
        w = csv.writer(fh)
        w.writerow(["output_file", "bytes_62.0.1", "bytes_v0.13", "identical_from_line_2"])
        for f in files:
            sa = (da / f).stat().st_size if (da / f).exists() else ""
            sb = (db / f).stat().st_size if (db / f).exists() else ""
            w.writerow([f, sa, sb, "yes" if f not in diff else "NO"])
    for tag, d in (("62.0.1", da), ("v0.13", db)):
        log = (d / "run.log").read_text(errors="ignore").splitlines()
        tail = log if len(log) <= 30 else log[:12] + ["   ..."] + log[-12:]
        (dest / f"{m}_run_tail_{tag}.log").write_text("\n".join(tail) + "\n")
        if (d / "basin_wb_yr.txt").exists():
            shutil.copy2(d / "basin_wb_yr.txt", dest / f"{m}_basin_wb_yr_{tag}.txt")
    try:
        plot_model(m, da, db, dest / f"{m}_62.0.1_vs_v0.13.png", len(files), len(diff))
    except Exception as e:          # the figure is a convenience; the file comparison is the test
        print(f"  (no figure: {e})")


def _yearly(path: Path) -> list[dict]:
    rows, cols = [], None
    for i, l in enumerate(path.read_text(errors="ignore").splitlines()):
        tok = l.split()
        if cols is None:
            if "jday" in tok:
                cols = tok
            continue
        # the header can list more names than a row has values (basin_wb_yr: 51 vs 49): pair from the left
        if len(tok) > 8 and tok[0].isdigit():
            row = {}
            for k, v in zip(cols, tok):
                try:
                    row[k] = float(v)
                except ValueError:
                    pass
            rows.append(row)
    return rows


def plot_model(m: str, da: Path, db: Path, png: Path, nfiles: int, ndiff: int) -> None:
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    ya, yb = _yearly(da / "basin_wb_yr.txt"), _yearly(db / "basin_wb_yr.txt")
    cols = [c for c in ("precip", "et", "wateryld", "perc", "irr") if ya and c in ya[0]]
    maxdiff = max((abs(a[c] - b[c]) for a, b in zip(ya, yb) for c in ya[0] if c in b), default=float("nan"))
    plt.rcParams.update({"font.size": 9, "axes.spines.top": False, "axes.spines.right": False})
    f, ax = plt.subplots(figsize=(7.5, 3.8))
    colors = ["#4c72b0", "#dd8452", "#55a868", "#8172b3", "#c44e52"]
    for c, colr in zip(cols, colors):
        ax.plot([r["yr"] for r in ya], [r[c] for r in ya], color=colr, lw=1.6, label=c)
        ax.plot([r["yr"] for r in yb], [r[c] for r in yb], ls="none", marker="o", ms=4, mfc="none", color=colr)
    ax.set_ylabel("mm per year (basin)")
    ax.set_title(f"{m}, water allocation off: {nfiles - ndiff} of {nfiles} output files identical; "
                 f"largest yearly difference {maxdiff:g}", loc="left", fontsize=9)
    from matplotlib.lines import Line2D
    h, _ = ax.get_legend_handles_labels()
    h += [Line2D([], [], color="#333333", lw=1.6, label="62.0.1 (line)"),
          Line2D([], [], color="#333333", ls="none", marker="o", mfc="none", label="v0.13 (circles)")]
    ax.legend(handles=h, frameon=False, fontsize=7.5, loc="upper left", bbox_to_anchor=(1.0, 1.0))
    ax.text(0.0, -0.16, "Source: basin_wb_yr.txt of each run; every other output file compared line by line",
            transform=ax.transAxes, fontsize=7, color="#666666")
    f.tight_layout()
    f.savefig(png, dpi=150)


def run_model(src: Path, dst: Path, exe: Path, timeout: int) -> bool:
    if dst.exists():
        shutil.rmtree(dst)
    shutil.copytree(src, dst)
    time.sleep(1.1)
    (dst / ".run_start").write_text("")
    with open(dst / "run.log", "w") as log:
        rc = subprocess.run([str(exe.resolve())], cwd=dst, stdout=log, stderr=subprocess.STDOUT,
                            timeout=timeout).returncode
    ok = rc == 0 and "Execution successfully completed" in (dst / "run.log").read_text(errors="ignore")
    print(f"  {dst.name}: {'finished' if ok else f'FAILED (exit code {rc}), see run.log'}")
    return ok


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--exe-a", type=Path, required=True, help="reference program (SWAT+ 62.0.1)")
    ap.add_argument("--exe-b", type=Path, required=True, help="program to test (this branch)")
    ap.add_argument("--model", type=Path, action="append", required=True)
    ap.add_argument("--work", type=Path, default=Path("compare_runs"))
    ap.add_argument("--timeout", type=int, default=3600)
    ap.add_argument("--save", type=Path, help="write a small copy for the repository (tables, log tails, figure)")
    ap.add_argument("--clean", action="store_true", help="delete the run folders after comparing (Ames_sub1 writes ~10 GB per run)")
    a = ap.parse_args()
    for e in (a.exe_a, a.exe_b):
        if not e.is_file():
            sys.exit(f"program not found: {e}")
    a.work.mkdir(parents=True, exist_ok=True)
    fails = 0
    for m in a.model:
        if not (m / "file.cio").is_file():
            sys.exit(f"not a SWAT+ model folder: {m}")
        print(f"{m.name}:")
        da, db = a.work / f"{m.name}_a", a.work / f"{m.name}_b"
        if not (run_model(m, da, a.exe_a, a.timeout) & run_model(m, db, a.exe_b, a.timeout)):
            fails += 1
            continue
        files = sorted(outputs(da, (da / ".run_start").stat().st_mtime) |
                       outputs(db, (db / ".run_start").stat().st_mtime))
        diff = []
        for f in files:
            fa, fb = da / f, db / f
            if not fa.exists() or not fb.exists():
                diff.append(f + " (only in one run)")
            elif not same_after_first_line(fa, fb):
                diff.append(f)
        print(("PASS  " if not diff else "FAIL  ") + f"{m.name}: {len(files) - len(diff)} of {len(files)} "
              "output files identical" + ("" if not diff else ";  differ: " + ", ".join(diff[:8])))
        fails += bool(diff)
        if a.save:
            save_model(m.name, da, db, files, diff, a.save)
        if a.clean:
            shutil.rmtree(da, ignore_errors=True)
            shutil.rmtree(db, ignore_errors=True)
    print("\nall identical" if not fails else f"\n{fails} model(s) differ or failed")
    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()
