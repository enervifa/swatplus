#!/usr/bin/env python3
"""Scenario test of the paddy <-> water allocation bridge on refdata/Osu_1hru.

Osu_1hru (shipped with SWAT+) = one 10 ha rice paddy HRU, one aquifer, one channel, 2010-2023
(nyskip 3: results printed for 2013-2023). Every scenario is a copy of it with small input changes.

    python paddy_wallo_scenarios.py build   --ref <swatplus>/refdata/Osu_1hru --out runs
    python paddy_wallo_scenarios.py run     --out runs --exe-new <this branch's exe> [--exe-old <62.0.1 exe>]
    python paddy_wallo_scenarios.py check   --out runs
    python paddy_wallo_scenarios.py plot    --out runs --fig <folder>
    python paddy_wallo_scenarios.py save    --out runs --dest <folder>   (small copy of each run for the repo)
    python paddy_wallo_scenarios.py compare --a runs_v011 --b runs     (two builds, same scenarios)

Scenarios
  S0_old      unchanged 62.0.1 exe, no water allocation   -> reference (optional)
  S0_new      this branch,          no water allocation   -> must equal S0_old (bridge does nothing)
  S1_unl      62.0.1 POU/POD, unlimited source            -> paddy gets the same water as S0
  S2_aqu      62.0.1 POU/POD, aquifer source              -> aquifer water is used for paddy irrigation
  S3_cap      as S2, capped at 0.002 m3/s (~1.7 mm/day on 10 ha) -> shortage, unmet demand
  S4_w620_unl 62.0.0 water_allocation.wro, unlimited      -> paddy gets the same water as S0
  S5_w620_aqu 62.0.0 water_allocation.wro, aquifer        -> aquifer water is used for paddy irrigation

check exits with code 1 if any check FAILs (usable in CI). A small, known difference is reported as
KNOWN and does not fail: with water allocation the first paddy fill of a season can come one day
later than with the native unlimited source (the fill is requested at the start of the day, the
native 'irrigate' fills it the same day), so a season can get 1-5 % less water.
"""
from __future__ import annotations

import argparse
import math
import re
import shutil
import subprocess
import sys
from pathlib import Path

HRU_AREA_HA = 10.0
CAP_M3S = 0.002
PARITY_TOL = 0.01      # 1 % (or 1 mm): PASS
KNOWN_TOL = 0.05       # up to 5 % LESS water than the native fill: KNOWN (one-day first-fill lag)

SCENARIOS = {
    "S0_old": {"exe": "old", "pod": None},
    "S0_new": {"exe": "new", "pod": None},
    "S1_unl": {"exe": "new", "pod": "unl", "rate_max": 5.0},
    "S2_aqu": {"exe": "new", "pod": "aqu", "rate_max": 5.0},
    "S3_cap": {"exe": "new", "pod": "aqu", "rate_max": CAP_M3S},
    "S4_w620_unl": {"exe": "new", "w620": "unl"},
    "S5_w620_aqu": {"exe": "new", "w620": "aqu"},
}


# ----------------------------------------------------------------- build
def write_wallo_inputs(d: Path, pod: str, rate_max: float) -> None:
    """62.0.1 POU/POD inputs: one irrigation place of use serving HRU 1 from one source."""
    (d / "water_hru_irr.wal").write_text(
        "water_hru_irr.wal: paddy_wallo scenario test\n"
        "1\n"
        "name hrus\n"
        "paddy_irr 1\n"
        "1 pad_irr_r\n")            # paddy decision table already in Osu_1hru lum.dtl
    # POU: id name typ typ_num pods pors dtbl_mx rate_max(m3/s) dtbl_pod_fr dtbl_por_fr
    # POD: pp num name typ typ_num conv_typ conv_num dtbl_min const_min dtbl_wdraw ann_max frac comp
    #   const_min (aquifer) = withdraw while water-table depth < const_min (m): 100 = always
    #   ann_max is compared with the cumulative withdrawal: keep it very large
    (d / "place_of_use.wro").write_text(
        "place_of_use.wro: paddy_wallo scenario test\n"
        "1\n"
        "id name typ typ_num pods pors dtbl_mx rate_max dtbl_pod_fr dtbl_por_fr\n"
        f"1 paddy_pou irr 1 1 0 null {rate_max:.6f} null null\n"
        f"1 1 src1 {pod} 1 pipe 0 null 100.0 null 1.0e6 1.0 n\n")
    # POD: num name typ typ_num pous (pou_num pou_name pod_num typ typ_num right)
    (d / "point_of_diver.wro").write_text(
        "point_of_diver.wro: paddy_wallo scenario test\n"
        "1\n"
        "num name typ typ_num pous pou_num pou_name pod_num typ typ_num right\n"
        f"1 src1 {pod} 1 1 1 paddy_pou 1 irr 1 senior\n")
    set_water_rights(d, "place_of_use.wro  point_of_diver.wro")


def write_w620_inputs(d: Path, src: str) -> None:
    """62.0.0 water_allocation.wro: one object, one dtbl_lum transfer to HRU 1 (the paddy)."""
    # source record: typ num conv_typ conv_num dtbl_lim wdraw_lim frac comp
    src_rec = "unl 0 null 0 null 0 1.0 n" if src == "unl" else "aqu 1 null 0 null 0 1.0 n"
    (d / "water_allocation.wro").write_text(
        "water_allocation.wro: paddy_wallo scenario test (62.0.0 format)\n"
        "1\n"
        "name rule_typ trn_obs\n"
        "paddy_wro high_right_first 1\n"
        "num trn_typ trn_typ_name amount right src_num dtbl_src "
        "src_typ src_num conv_typ conv_num dtbl_lim wdraw_lim frac comp rcv_typ rcv_num rcv_frac\n"
        f"1 dtbl_lum pad_irr_r 0 sr 1 null {src_rec} hru 1 0\n")
    set_water_rights(d, "water_allocation.wro  null")


def set_water_rights(d: Path, files: str) -> None:
    cio = (d / "file.cio").read_text().splitlines()
    for i, line in enumerate(cio):
        if line.startswith("water_rights"):
            cio[i] = "water_rights      " + files
    (d / "file.cio").write_text("\n".join(cio) + "\n")


def set_print_daily(d: Path, objects=("hru_wb", "aquifer", "water_allo")) -> None:
    """Daily + yearly output for these objects. Also switch print.prt to read objects by NAME
    (2nd flag on the csvout line): Osu_1hru's print.prt has an extra hru_cb line, so the default
    reading by line position puts the aquifer switch on another object (no aquifer_day.txt)."""
    p = d / "print.prt"
    out = []
    lines = p.read_text().splitlines()
    for i, line in enumerate(lines):
        tok = line.split()
        if i > 0 and lines[i - 1].split()[:1] == ["csvout"] and len(tok) == 3:
            line = f"{tok[0]:<14}{'y':<14}{tok[2]}"
        if tok and tok[0] in objects and len(tok) == 5:
            line = f"{tok[0]:<24} {'y':>10} {'n':>13} {'y':>13} {'y':>13}"
        out.append(line)
    p.write_text("\n".join(out) + "\n")


def build(ref: Path, out: Path) -> None:
    if not (ref / "file.cio").is_file():
        sys.exit(f"--ref {ref} is not a SWAT+ model folder (no file.cio)")
    out.mkdir(parents=True, exist_ok=True)
    for name, cfg in SCENARIOS.items():
        d = out / name
        if d.exists():
            shutil.rmtree(d)
        shutil.copytree(ref, d)
        set_print_daily(d)
        if cfg.get("pod"):
            write_wallo_inputs(d, cfg["pod"], cfg["rate_max"])
        if cfg.get("w620"):
            write_w620_inputs(d, cfg["w620"])
        print(f"built {d}")


# ------------------------------------------------------------------- run
def run(out: Path, exe_old: Path | None, exe_new: Path, timeout: int) -> None:
    if not exe_new.is_file():
        sys.exit(f"--exe-new not found: {exe_new}")
    if exe_old is not None and not exe_old.is_file():
        sys.exit(f"--exe-old not found: {exe_old}  (leave --exe-old out to skip the S0_old reference run)")
    for name, cfg in SCENARIOS.items():
        exe = exe_old if cfg["exe"] == "old" else exe_new
        if exe is None:
            print(f"skipping {name} (no --exe-old given)")
            continue
        d = out / name
        if not (d / "file.cio").is_file():
            sys.exit(f"{d} has no model inputs: run the 'build' step first")
        for f in d.glob("*.txt"):
            if f.name.endswith(("_day.txt", "_mon.txt", "_yr.txt", "_aa.txt")) or f.name == "run.log":
                f.unlink()                       # never let 'check' read a previous run
        (d / "run.log").unlink(missing_ok=True)
        print(f"running {name} with {exe.name} ...", flush=True)
        with open(d / "run.log", "w") as log:
            rc = subprocess.run([str(exe.resolve())], cwd=d, stdout=log,
                                stderr=subprocess.STDOUT, timeout=timeout).returncode
        print(f"  exit code {rc}")
        if rc != 0:
            lines = (d / "run.log").read_text(errors="ignore").splitlines()
            for l in [l for l in lines[:12] if l.strip()][:6] + ["..."] + lines[-4:]:
                print("    | " + l)


# ----------------------------------------------------------------- parse
def read_swat_table(path: Path) -> list[dict]:
    """SWAT+ .txt output: title, header, units, rows (whitespace separated)."""
    if not path.exists():
        return []
    lines = path.read_text(errors="ignore").splitlines()
    hdr_i = next((i for i, l in enumerate(lines[:6]) if re.search(r"\bjday\b", l)), None)
    if hdr_i is None:
        return []
    cols = lines[hdr_i].split()
    rows = []
    for l in lines[hdr_i + 1:]:
        tok = l.split()
        if len(tok) != len(cols):
            continue
        try:
            float(tok[0])
        except ValueError:
            continue
        rows.append(dict(zip(cols, tok)))
    return rows


def num(row: dict, key: str) -> float:
    return float(row[key])


def read_pw_day(path: Path) -> list[dict]:
    lines = path.read_text().splitlines()
    cols = lines[0].split()
    return [dict(zip(cols, l.split())) for l in lines[1:] if l.strip()]


def stor_key(row: dict) -> str:
    return "stor" if "stor" in row else next(k for k in row if k.startswith("stor"))


# ----------------------------------------------------------------- check
class Checker:
    def __init__(self) -> None:
        self.fails = 0
        self.known = 0

    def ok(self, cond: bool, msg: str) -> None:
        print(("PASS  " if cond else "FAIL  ") + msg)
        if not cond:
            self.fails += 1

    def parity(self, label: str, got: float, ref: float) -> None:
        """PASS within 1 % (or 1 mm); KNOWN when 1-5 % lower (first-fill lag); else FAIL."""
        diff = got - ref
        msg = f"{label}: {got:.1f} mm vs {ref:.1f} mm ({100 * diff / ref if ref else 0:+.1f} %)"
        if math.isnan(got):
            self.ok(False, msg)
        elif abs(diff) <= max(1.0, PARITY_TOL * ref):
            self.ok(True, msg)
        elif diff < 0 and -diff <= KNOWN_TOL * ref:
            print("KNOWN " + msg + "  first paddy fill one day later (see README)")
            self.known += 1
        else:
            self.ok(False, msg)


def yearly_irr(d: Path) -> dict[int, float]:
    return {int(r["yr"]): num(r, "irr") for r in read_swat_table(d / "hru_wb_yr.txt")}


def check(out: Path) -> int:
    if not out.is_dir():
        sys.exit(f"{out} does not exist: run the 'build' and 'run' steps first")
    c = Checker()
    s0o, s0n, s1, s2, s3, s4, s5 = (out / n for n in SCENARIOS)

    have_old = (s0o / "hru_wb_yr.txt").exists()
    if not have_old:
        print("NOTE  S0_old not run (no --exe-old): T1 regression against 62.0.1 skipped")
    for d in (s0n, s1, s2, s3, s4, s5):
        rows = read_swat_table(d / "hru_wb_yr.txt")
        c.ok(len(rows) > 0, f"T0 {d.name}: run finished ({len(rows)} years in hru_wb_yr.txt)")
    if c.fails:
        print("\nSome runs stopped early: see run.log in those folders.")
        return 1

    # T1 water allocation off: this branch gives exactly the 62.0.1 results
    for f in ("hru_wb_yr.txt", "aquifer_yr.txt", "hru_wb_day.txt"):
        a, b = s0o / f, s0n / f
        if have_old and a.exists() and b.exists():
            c.ok(a.read_text().splitlines()[1:] == b.read_text().splitlines()[1:],
                 f"T1 allocation off, identical to 62.0.1: {f}")
    c.ok(not (s0n / "paddy_wallo_day.txt").exists(), "T1 no bridge output when water allocation is off")

    # T2 unlimited source: the paddy gets the same water as the native unlimited fill
    i0, i1 = yearly_irr(s0n), yearly_irr(s1)
    for yr in sorted(i0):
        c.parity(f"T2 same water, 62.0.1 design, {yr}", i1.get(yr, math.nan), i0[yr])

    # T3 daily accounting in paddy_wallo_day.txt
    for d in (s1, s2, s3):
        pw = d / "paddy_wallo_day.txt"
        c.ok(pw.exists(), f"T3 {d.name}: paddy_wallo_day.txt written")
        if not pw.exists():
            continue
        rows = read_pw_day(pw)
        neg = sum(1 for r in rows if min(float(r["demand_m3"]), float(r["deliv_m3"]), float(r["carry_m3"])) < -1e-6)
        over = sum(1 for r in rows if float(r["deliv_m3"]) > float(r["demand_m3"]) + 1e-3)
        bad = sum(1 for r in rows if any(v.lower() in ("nan", "infinity", "-nan") or v.startswith("***")
                                         for v in r.values()))
        c.ok(neg == 0, f"T3 {d.name}: no negative demand/delivery/carry-over ({neg} rows)")
        c.ok(over == 0, f"T3 {d.name}: delivery never above demand ({over} rows)")
        c.ok(bad == 0, f"T3 {d.name}: no NaN or overflow ({bad} rows)")
        if d is not s1:
            carry = sum(float(r["carry_m3"]) for r in rows)
            c.ok(carry < 1e-3, f"T3 {d.name}: aquifer served at start of day, no carry-over ({carry:.3f} m3)")
        mism = sum(1 for r in rows if float(r["deliv_m3"]) > 1.0 and
                   abs(float(r["applied_mm"]) - float(r["deliv_m3"]) / (HRU_AREA_HA * 10.0))
                   > 0.01 * float(r["applied_mm"]) + 0.01)
        c.ok(mism == 0, f"T3 {d.name}: applied mm = delivered m3 / (area x 10) ({mism} mismatches)")

    # T4 capped source: never above the cap, demand left unmet, less water in total
    if (s3 / "paddy_wallo_day.txt").exists():
        rows = read_pw_day(s3 / "paddy_wallo_day.txt")
        cap = CAP_M3S * 86400.0
        over = sum(1 for r in rows if float(r["deliv_m3"]) > cap + 1e-3)
        short = sum(1 for r in rows if float(r["demand_m3"]) > float(r["deliv_m3"]) + 1e-3)
        c.ok(over == 0, f"T4 cap {cap:.1f} m3/day never exceeded ({over} days over)")
        c.ok(short > 0, f"T4 shortage shows as unmet demand ({short} days short)")
        i3 = yearly_irr(s3)
        c.ok(sum(i3.values()) < sum(i1.values()),
             f"T4 capped {sum(i3.values()):.0f} mm < unlimited {sum(i1.values()):.0f} mm")

    # T5 aquifer source: the aquifer ends lower than without water allocation
    a0 = read_swat_table(s0n / "aquifer_yr.txt")
    a2 = read_swat_table(s2 / "aquifer_yr.txt")
    if a0 and a2:
        k = stor_key(a0[-1])
        c.ok(num(a2[-1], k) < num(a0[-1], k),
             f"T5 aquifer water used for irrigation: storage {num(a2[-1], k):.1f} < {num(a0[-1], k):.1f} mm")

    # T6 62.0.0 design inside 62.0.1
    for d in (s4, s5):
        log = (d / "diagnostics.out").read_text(errors="ignore") if (d / "diagnostics.out").exists() else ""
        c.ok("62.0.0 format read" in log, f"T6 {d.name}: diagnostics.out says water_allocation.wro was read")
        w = d / "wallo620_day.txt"
        c.ok(w.exists(), f"T6 {d.name}: wallo620_day.txt written")
        if w.exists():
            rows = [l.split() for l in w.read_text().splitlines()[1:] if l.strip()]
            over = sum(1 for r in rows if float(r[10]) > float(r[9]) + 1e-3)
            c.ok(over == 0, f"T6 {d.name}: withdrawn never above demand ({over} rows)")
    i4 = yearly_irr(s4)
    for yr in sorted(i0):
        c.parity(f"T6 same water, 62.0.0 design, {yr}", i4.get(yr, math.nan), i0[yr])
    a5 = read_swat_table(s5 / "aquifer_yr.txt")
    if a0 and a5:
        k = stor_key(a0[-1])
        c.ok(num(a5[-1], k) < num(a0[-1], k),
             f"T6 aquifer water used for irrigation (62.0.0 design): storage {num(a5[-1], k):.1f} < {num(a0[-1], k):.1f} mm")

    print(f"\n{c.fails} FAIL, {c.known} KNOWN" + ("" if c.fails else "  -> all checks passed"))
    return 1 if c.fails else 0


# --------------------------------------------------------------- compare
def compare(a: Path, b: Path) -> int:
    """Two builds on the same scenarios: every *_day/_yr/_aa output and paddy_wallo_day.txt identical
    (the first line of SWAT+ outputs holds the version and date, so it is skipped)."""
    fails = 0
    for name in SCENARIOS:
        da, db = a / name, b / name
        if not (da / "hru_wb_yr.txt").exists() or not (db / "hru_wb_yr.txt").exists():
            print(f"SKIP  {name}: not run in both")
            continue
        files = sorted({f.name for f in da.glob("*.txt")} | {f.name for f in db.glob("*.txt")})
        files = [f for f in files if f.endswith(("_day.txt", "_yr.txt", "_aa.txt"))]
        diff = []
        for f in files:
            fa, fb = da / f, db / f
            if not fa.exists() or not fb.exists():
                diff.append(f + " (missing in one)")
            elif fa.read_text(errors="ignore").splitlines()[1:] != fb.read_text(errors="ignore").splitlines()[1:]:
                diff.append(f)
        print(("PASS  " if not diff else "FAIL  ") + f"{name}: {len(files) - len(diff)}/{len(files)} output files identical"
              + ("" if not diff else "  differ: " + ", ".join(diff[:6])))
        fails += bool(diff)
    print("\nall identical" if not fails else f"\n{fails} scenario(s) differ")
    return 1 if fails else 0


# ------------------------------------------------------------------ save
def _stream_rows(path: Path):
    """rows of a (possibly large) SWAT+ daily output, read line by line"""
    with open(path, errors="ignore") as fh:
        cols = None
        for i, l in enumerate(fh):
            tok = l.split()
            if cols is None:
                if i < 6 and "jday" in tok:
                    cols = tok
                continue
            if len(tok) != len(cols):
                continue
            try:
                float(tok[0])
            except ValueError:
                continue
            yield dict(zip(cols, tok))


def save_run(d: Path, dest: Path) -> None:
    """Small, readable copy of one run for the repository (the full daily files are several MB each):
    run_tail.log, hru_wb_yr.txt (+ aquifer/reservoir yearly, diagnostics.out), monthly_hru.csv and
    monthly_source.csv built from the daily outputs."""
    import csv
    dest.mkdir(parents=True, exist_ok=True)
    log = (d / "run.log").read_text(errors="ignore").splitlines() if (d / "run.log").exists() else []
    tail = log if len(log) <= 30 else log[:12] + ["   ..."] + log[-12:]
    (dest / "run_tail.log").write_text("\n".join(tail) + "\n")
    for f in ("hru_wb_yr.txt", "aquifer_yr.txt", "reservoir_yr.txt", "diagnostics.out"):
        if (d / f).exists():
            shutil.copy2(d / f, dest / f)

    # per HRU and month: water balance + water allocation
    hru: dict[tuple, dict] = {}
    if (d / "hru_wb_day.txt").exists():
        for r in _stream_rows(d / "hru_wb_day.txt"):
            k = (int(r["yr"]), int(r["mon"]), int(r["unit"]))
            m = hru.setdefault(k, {"precip_mm": 0., "irr_mm": 0., "et_mm": 0., "surq_gen_mm": 0., "perc_mm": 0.,
                                   "deliv_m3": 0., "days_short": 0, "days_demand": 0})
            for c in ("precip", "irr", "et", "surq_gen", "perc"):
                m[c + "_mm"] += float(r[c])
    if (d / "paddy_wallo_day.txt").exists():
        for r in read_pw_day(d / "paddy_wallo_day.txt"):
            k = (int(r["yr"]), int(r["mon"]), int(r["hru"]))
            m = hru.setdefault(k, {"precip_mm": 0., "irr_mm": 0., "et_mm": 0., "surq_gen_mm": 0., "perc_mm": 0.,
                                   "deliv_m3": 0., "days_short": 0, "days_demand": 0})
            m["deliv_m3"] += float(r["deliv_m3"])
            if float(r["demand_m3"]) > 1e-3:
                m["days_demand"] += 1
            if float(r["demand_m3"]) > float(r["deliv_m3"]) + 1e-3:
                m["days_short"] += 1
    if hru:
        with open(dest / "monthly_hru.csv", "w", newline="") as fh:
            w = csv.writer(fh)
            cols = ["precip_mm", "irr_mm", "et_mm", "surq_gen_mm", "perc_mm", "deliv_m3", "days_demand", "days_short"]
            w.writerow(["yr", "mon", "hru"] + cols)
            for k in sorted(hru):
                w.writerow(list(k) + [round(hru[k][c], 3) if isinstance(hru[k][c], float) else hru[k][c] for c in cols])

    # per month: reservoir and aquifer (end-of-month storage, monthly flows)
    src: dict[tuple, dict] = {}
    if (d / "reservoir_day.txt").exists():
        for r in _stream_rows(d / "reservoir_day.txt"):
            m = src.setdefault((int(r["yr"]), int(r["mon"])), {})
            m["res_stor_end_m3"] = float(r["flo_stor"])
            for c in ("flo_in", "flo_out", "evap", "seep"):
                m["res_" + c + "_m3"] = m.get("res_" + c + "_m3", 0.) + float(r[c])
    if (d / "aquifer_day.txt").exists():
        for r in _stream_rows(d / "aquifer_day.txt"):
            m = src.setdefault((int(r["yr"]), int(r["mon"])), {})
            m["aqu_stor_end_mm"] = float(r[stor_key(r)])
    if src:
        cols = sorted({c for v in src.values() for c in v})
        with open(dest / "monthly_source.csv", "w", newline="") as fh:
            w = csv.writer(fh)
            w.writerow(["yr", "mon"] + cols)
            for k in sorted(src):
                w.writerow(list(k) + [round(src[k].get(c, float("nan")), 3) for c in cols])


def save(out: Path, dest: Path, names) -> None:
    for name in names:
        d = out / name
        if (d / "run.log").exists():
            save_run(d, dest / name)
            print(f"saved {dest / name}")


# ------------------------------------------------------------------ plot
def daily_series(path: Path, col: str):
    import datetime as dt
    rows = read_swat_table(path)
    days = [dt.date(int(r["yr"]), 1, 1) + dt.timedelta(days=int(r["jday"]) - 1) for r in rows]
    return days, [num(r, col) for r in rows]


def plot(out: Path, fig: Path) -> None:
    import itertools
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    import matplotlib.dates as mdates

    fig.mkdir(parents=True, exist_ok=True)
    plt.rcParams.update({"font.size": 9, "axes.spines.top": False, "axes.spines.right": False})
    style = {  # label, color, line style
        "S0_new": ("No water allocation (native unlimited fill)", "#222222", "-"),
        "S1_unl": ("62.0.1 design, unlimited source", "#1f77b4", "--"),
        "S4_w620_unl": ("62.0.0 design, unlimited source", "#17becf", ":"),
        "S2_aqu": ("62.0.1 design, aquifer source", "#2ca02c", "--"),
        "S5_w620_aqu": ("62.0.0 design, aquifer source", "#98df8a", ":"),
        "S3_cap": ("62.0.1 design, aquifer capped 0.002 m3/s", "#d62728", "-"),
    }

    # Figure 1: cumulative paddy irrigation (same water from every source; less when capped)
    f1, ax = plt.subplots(figsize=(7.5, 4.0))
    for name, (lab, colr, ls) in style.items():
        p = out / name / "hru_wb_day.txt"
        if not p.exists():
            continue
        days, irr = daily_series(p, "irr")
        ax.plot(days, list(itertools.accumulate(irr)), color=colr, ls=ls, lw=1.6, label=lab)
    ax.set_ylabel("Cumulative paddy irrigation (mm)")
    ax.set_title("Osu_1hru paddy: the same water through water allocation; less when the source is capped",
                 fontsize=9, loc="left")
    ax.xaxis.set_major_locator(mdates.YearLocator(2))
    ax.xaxis.set_major_formatter(mdates.DateFormatter("%Y"))
    ax.legend(frameon=False, fontsize=8)
    ax.text(0.0, -0.16, "Source: hru_wb_day.txt, column irr (HRU 1, 10 ha)", transform=ax.transAxes,
            fontsize=7, color="#666666")
    f1.tight_layout()
    f1.savefig(fig / "osu_cumulative_irrigation.png", dpi=150)

    # Figure 2: (a) aquifer water used for irrigation; (b) daily delivery with and without the cap; (c) ponding depth
    import datetime as dt
    f2, (a1, a2, a3) = plt.subplots(3, 1, figsize=(7.5, 8.6))
    for name in ("S0_new", "S2_aqu", "S5_w620_aqu", "S3_cap"):
        p = out / name / "aquifer_day.txt"
        if not p.exists():
            continue
        rows = read_swat_table(p)
        days, st = daily_series(p, stor_key(rows[0]))
        lab, colr, ls = style[name]
        a1.plot(days, st, color=colr, ls=ls, lw=1.3, label=lab)
    a1.set_ylabel("Aquifer storage (mm)")
    a1.set_title("(a) Aquifer water is used for paddy irrigation: storage drops each rice season", fontsize=9, loc="left")
    a1.xaxis.set_major_locator(mdates.YearLocator(2))
    a1.xaxis.set_major_formatter(mdates.DateFormatter("%Y"))
    a1.legend(frameon=False, fontsize=7)
    a1.text(0.0, -0.22, "Source: aquifer_day.txt, column stor", transform=a1.transAxes, fontsize=7, color="#666666")

    p2, p3 = out / "S2_aqu" / "paddy_wallo_day.txt", out / "S3_cap" / "paddy_wallo_day.txt"
    if p2.exists() and p3.exists():
        r2, r3 = read_pw_day(p2), read_pw_day(p3)
        # the season where the cap leaves most demand unmet
        unmet: dict[int, float] = {}
        for r in r3:
            if float(r["demand_m3"]) > float(r["deliv_m3"]) + 1e-3:
                unmet[int(r["yr"])] = unmet.get(int(r["yr"]), 0) + 1
        yr = max(unmet, key=unmet.get) if unmet else int(r3[0]["yr"])

        def season(rows):
            sel = [r for r in rows if int(r["yr"]) == yr and 4 <= int(r["mon"]) <= 10]
            return [dt.date(yr, 1, 1) + dt.timedelta(days=int(r["jday"]) - 1) for r in sel], sel
        d2, s2 = season(r2)
        d3, s3 = season(r3)
        a2.bar(d2, [max(float(r["deliv_m3"]), 0.1) for r in s2], width=1.0, color="#2ca02c", alpha=0.6,
               label="aquifer source, no cap (S2_aqu)")
        a2.bar(d3, [max(float(r["deliv_m3"]), 0.1) for r in s3], width=1.0, color="#d62728",
               label="aquifer source, capped (S3_cap)")
        a2.axhline(CAP_M3S * 86400, color="#333333", lw=0.8, ls="--")
        a2.text(d3[0], CAP_M3S * 86400 * 1.25, f"cap {CAP_M3S * 86400:.0f} m3/day", fontsize=7)
        a2.set_yscale("log")
        a2.set_ylim(1, 2e4)
        a2.set_ylabel("Delivered (m3/day, log)")
        a2.set_title(f"(b) {yr}: daily water delivered to the paddy; never above the cap", fontsize=9, loc="left")
        a2.xaxis.set_major_formatter(mdates.DateFormatter("%b"))
        a2.legend(frameon=False, fontsize=7, loc="upper right")
        a3.plot(d2, [float(r["depth_mm"]) for r in s2], color="#2ca02c", lw=1.4, label="no cap (S2_aqu)")
        a3.plot(d3, [float(r["depth_mm"]) for r in s3], color="#d62728", lw=1.4, label="capped (S3_cap)")
        a3.set_ylabel("Ponding depth (mm)")
        a3.set_title(f"(c) {yr}: with the cap the paddy cannot hold its ponding depth", fontsize=9, loc="left")
        a3.xaxis.set_major_formatter(mdates.DateFormatter("%b"))
        a3.legend(frameon=False, fontsize=7, loc="upper right")
        a3.text(0.0, -0.22, "Source: paddy_wallo_day.txt (S2_aqu, S3_cap), columns deliv_m3, depth_mm",
                transform=a3.transAxes, fontsize=7, color="#666666")
    f2.tight_layout()
    f2.savefig(fig / "osu_source_and_cap.png", dpi=150)
    print(f"wrote {fig / 'osu_cumulative_irrigation.png'} and {fig / 'osu_source_and_cap.png'}")


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    b = sub.add_parser("build"); b.add_argument("--ref", type=Path, required=True); b.add_argument("--out", type=Path, default=Path("runs"))
    r = sub.add_parser("run"); r.add_argument("--out", type=Path, default=Path("runs"))
    r.add_argument("--exe-old", type=Path, default=None, help="unchanged 62.0.1 exe (optional)")
    r.add_argument("--exe-new", type=Path, required=True)
    r.add_argument("--timeout", type=int, default=1800)
    k = sub.add_parser("check"); k.add_argument("--out", type=Path, default=Path("runs"))
    p = sub.add_parser("plot"); p.add_argument("--out", type=Path, default=Path("runs")); p.add_argument("--fig", type=Path, default=Path("figures"))
    v = sub.add_parser("save"); v.add_argument("--out", type=Path, default=Path("runs")); v.add_argument("--dest", type=Path, required=True)
    c = sub.add_parser("compare"); c.add_argument("--a", type=Path, required=True); c.add_argument("--b", type=Path, required=True)
    a = ap.parse_args()
    if a.cmd == "build":
        build(a.ref, a.out)
    elif a.cmd == "run":
        run(a.out, a.exe_old, a.exe_new, a.timeout)
    elif a.cmd == "check":
        sys.exit(check(a.out))
    elif a.cmd == "plot":
        plot(a.out, a.fig)
    elif a.cmd == "save":
        save(a.out, a.dest, SCENARIOS)
    else:
        sys.exit(compare(a.a, a.b))


if __name__ == "__main__":
    main()
