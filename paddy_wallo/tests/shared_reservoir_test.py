#!/usr/bin/env python3
"""Paddy and upland crop irrigated from the SAME reservoir: SWAT+ 62.0.1 vs this branch (v0.13).

The test model is built from refdata/Osu_1hru (shipped with SWAT+), so anyone can rerun it:
  HRU 1  the Osu rice paddy (10 ha), decision table pad_irr_r (irrigate, ponding)
  HRU 2  a copy of HRU 1 with an upland crop (agrl_lum, no ponding), decision table irr_upl
         (irr_demand 25 mm every 7 days while the crop grows)
  res 1  a small reservoir (principal volume 3 ha-m = 30,000 m3) fed by the channel, which
         drains both HRUs and the aquifer
Water allocation: one irrigation place of use with BOTH HRUs, each with its own decision table,
taking water from reservoir 1 (the reservoir keeps at least 10 % of its principal volume).

    python shared_reservoir_test.py build --ref <swatplus>/refdata/Osu_1hru --out shared
    python shared_reservoir_test.py run   --out shared --exe-new <v0.13 exe> --exe-old <62.0.1 exe>
    python shared_reservoir_test.py check --out shared
    python shared_reservoir_test.py plot  --out shared --fig <folder>
    python shared_reservoir_test.py save  --out shared --dest <folder>   (small copy of each run for the repo)

Runs
  off_old   62.0.1, water allocation off    -> reference: paddy fills from an unlimited source,
                                               the upland crop gets no water (irr_demand only asks)
  off_new   v0.13,  water allocation off    -> must equal off_old
  on_old    62.0.1, water allocation on     -> what 62.0.1 does with the same inputs
  on_new    v0.13,  water allocation on     -> both HRUs served from reservoir 1
  on_w620   v0.13,  62.0.0 water_allocation.wro, two transfers from reservoir 1
  short_new v0.13,  as on_new but the reservoir keeps 60 % of its principal volume -> shortage
Test D: reservoir + well (aquifer 1) for the same two HRUs
  d_backup_old  62.0.1, reservoir (keeps 60 %) + well as backup (comp y)
  d_backup_new  this branch, same inputs: the well covers what the reservoir cannot deliver
  d_split_new   this branch, fixed shares 70 % reservoir / 30 % well
  d_backup_w620 this branch, the backup with the 62.0.0 design (two sources in one transfer)
"""
from __future__ import annotations

import argparse
import re
import shutil
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from paddy_wallo_scenarios import read_swat_table, read_pw_day, set_print_daily, save  # noqa: E402

HRU_HA = 10.0
RES_PVOL_HAM, RES_EVOL_HAM, RES_PSA, RES_ESA = 3.0, 4.0, 1.5, 2.0   # ha-m, ha-m, ha, ha
RUNS = {
    "off_old":   {"exe": "old", "wallo": None},
    "off_new":   {"exe": "new", "wallo": None},
    "on_old":    {"exe": "old", "wallo": "pou", "keep": 0.10},
    "on_new":    {"exe": "new", "wallo": "pou", "keep": 0.10},
    "on_w620":   {"exe": "new", "wallo": "w620", "keep": 0.10},
    "short_new": {"exe": "new", "wallo": "pou", "keep": 0.60},
    # test D: reservoir + well (aquifer 1). Backup: the reservoir (keeps 60 %, so it runs short) is the
    # main source; the well covers what the reservoir could not deliver (comp y). Split: fixed shares.
    "d_backup_old":  {"exe": "old", "wallo": "pou", "keep": 0.60, "srcs": "backup"},
    "d_backup_new":  {"exe": "new", "wallo": "pou", "keep": 0.60, "srcs": "backup"},
    "d_split_new":   {"exe": "new", "wallo": "pou", "keep": 0.10, "srcs": "split"},
    "d_backup_w620": {"exe": "new", "wallo": "w620", "keep": 0.60, "srcs": "backup"},
}


# ---------------------------------------------------------------- build
def _rows(path: Path) -> list[str]:
    return path.read_text().splitlines()


def _add_line(path: Path, line: str) -> None:
    t = path.read_text().rstrip("\n")
    path.write_text(t + "\n" + line + "\n")


def _set_cio(d: Path, key: str, values: list[str]) -> None:
    lines = _rows(d / "file.cio")
    for i, l in enumerate(lines):
        if l.split()[:1] == [key]:
            # always a space after each name: a 20-character name (water_allocation.wro) must not
            # run into the next column ("water_allocation.wronull")
            lines[i] = f"{key:<18}" + "".join(f"{v:<18} " for v in values)
    (d / "file.cio").write_text("\n".join(lines) + "\n")


def _cio_values(d: Path, key: str) -> list[str]:
    for l in _rows(d / "file.cio"):
        if l.split()[:1] == [key]:
            return l.split()[1:]
    raise KeyError(key)


def build_model(ref: Path, d: Path) -> None:
    """Osu_1hru + HRU 2 (upland crop) + reservoir 1 below the channel."""
    shutil.copytree(ref, d)
    # object counts: hru 2, rtu 1, aqu 1, res 1, lcha 1 -> 6 objects
    oc = _rows(d / "object.cnt")
    hdr = oc[1].split()
    val = oc[2].split()
    val += ["0"] * (len(hdr) - len(val))
    v = dict(zip(hdr, val))
    v.update({"ls_area": "20", "tot_area": "20", "obj": "6", "hru": "2", "res": "1"})
    oc[2] = "".join(f"{v[h]:<12}" for h in hdr)
    (d / "object.cnt").write_text("\n".join(oc) + "\n")

    # HRU 2: same field, upland crop, no surface storage (not a paddy)
    con = _rows(d / "hru.con")
    tok = con[2].split()
    tok[0], tok[1], tok[2], tok[7] = "2", "hru0002", "2", "2"
    _add_line(d / "hru.con", "  ".join(tok))
    hd = _rows(d / "hru-data.hru")
    tok = hd[2].split()
    tok[0], tok[1], tok[5], tok[7] = "2", "hru0002", "upl_lum", "null"
    _add_line(d / "hru-data.hru", "  ".join(tok))

    # routing unit and landscape unit hold both HRUs
    rd = _rows(d / "rout_unit.def")
    rd[2] = "       1             rtu001         2      1      2"
    (d / "rout_unit.def").write_text("\n".join(rd) + "\n")
    _add_line(d / "rout_unit.ele", "       2  hru0002                    hru         2            1                 0")
    rc = _rows(d / "rout_unit.con")
    rc[2] = re.sub(r"(\s)10\.0000(\s)", r"\g<1>20.0000\2", rc[2], count=1)
    (d / "rout_unit.con").write_text("\n".join(rc) + "\n")
    ld = _rows(d / "ls_unit.def")
    ld[3] = "       1            rtu001       20.0000         2      1      2"
    (d / "ls_unit.def").write_text("\n".join(ld) + "\n")
    le = _rows(d / "ls_unit.ele")
    le[2] = "       1  hru0001                    hru           1     0.5             0.5             0.00000"
    (d / "ls_unit.ele").write_text("\n".join(le) + "\n")
    _add_line(d / "ls_unit.ele", "       2  hru0002                    hru           2     0.5             0.5             0.00000")
    ac = _rows(d / "aquifer.con")
    ac[2] = re.sub(r"(\s)10\.00000(\s)", r"\g<1>20.00000\2", ac[2], count=1)
    (d / "aquifer.con").write_text("\n".join(ac) + "\n")

    # channel now drains into reservoir 1; the reservoir is the outlet
    cc = _rows(d / "chandeg.con")
    tok = cc[2].split()
    tok = tok[:12] + ["1", "res", "1", "tot", "1.00000"]
    cc[2] = "  ".join(tok)
    (d / "chandeg.con").write_text("\n".join(cc) + "\n")
    wst = tok[8]
    (d / "reservoir.con").write_text(
        "reservoir.con: shared reservoir test\n"
        "      id  name                gis_id          area           lat           lon          elev       res"
        "               wst       cst      ovfl      rule   out_tot\n"
        f"       1  res01                    1       {RES_ESA:.4f}      35.52632     127.32895             0         1"
        f"    {wst}         0         0         0         0\n")
    (d / "reservoir.res").write_text(
        "reservoir.res: shared reservoir test\n"
        "id  name                 init       hyd       rel       sed       nut\n"
        "1   res01           init_res    hyd_res  drawdown_days  sedwet1   nutwet1\n")   # id first!
    (d / "hydrology.res").write_text(
        "hydrology.res: shared reservoir test (vol in ha-m, area in ha)\n"
        "name         yr_op   mon_op   area_ps   vol_ps   area_es   vol_es       k   evap_co   shp_co1   shp_co2\n"
        f"hyd_res          0        0   {RES_PSA:.3f}   {RES_PVOL_HAM:.3f}   {RES_ESA:.3f}   {RES_EVOL_HAM:.3f}"
        "   0.000   0.600   0.000   0.000\n")
    _add_line(d / "initial.res", "init_res                   res_half              null              null              null              null  null")
    _add_line(d / "om_water.ini",                 # flo = fraction of the principal volume at the start
              "res_half               0.50000       0.00000       0.00000       0.00000       0.00000       0.00000"
              "       0.00000       0.00000       0.00000       0.00000       0.00000       0.00000       0.00000")
    conn = _cio_values(d, "connect")
    conn[7] = "reservoir.con"
    _set_cio(d, "connect", conn)
    resv = _cio_values(d, "reservoir")
    resv[1], resv[2] = "reservoir.res", "hydrology.res"
    _set_cio(d, "reservoir", resv)

    # upland land use: generic crop agrl, planted day 130, harvested day 280 (Osu's agrl_lum is
    # unused there and does not plant: its table asks for a plant named "crop")
    _add_line(d / "landuse.lum", "upl_lum                           null         agrl_comm           upl_rot"
              "        rc_strow_g       cross_slope              null              null      convtill_res"
              "              null              null              null              null")
    _add_line(d / "management.sch", "upl_rot                           0          1\n    pl_hv_upl")
    # upland decision tables: planting/harvest, and irrigation demand only (the water must come
    # from water allocation)
    _add_line(d / "lum.dtl", "\n".join([
        "",
        "name                     conds      alts      acts       !upland crop: plant day 130, harvest day 280",
        "pl_hv_upl                    2         2         2",
        "var                        obj   obj_num           lim_var            lim_op     lim_const      alt1      alt2",
        "jday                       hru         0              null                 -     130.00000         =         -",
        "jday                       hru         0              null                 -     280.00000         -         =",
        "act_typ                    obj   obj_num              name            option         const        const2                fp  outcome",
        "plant                      hru         0             plant              agrl       0.00000       1.00000              null  y   n",
        "harvest_kill               hru         0        grain_harv              agrl       0.00000       1.00000             grain  n   y",
        "",
        "name                     conds      alts      acts       !upland crop: ask for 25 mm every 7 days while growing",
        "irr_upl                      2         1         1",
        "var                        obj   obj_num           lim_var            lim_op     lim_const      alt1",
        "days_irr                   hru         0              null                 -       7.00000         >",
        "plant_gro                  hru         0              null                 -       1.00000         =",
        "act_typ                    obj   obj_num              name            option         const        const2                fp  outcome",
        "irr_demand                 hru         0           upl_irr     sprinkler_med      25.00000      30.00000              null  y",
    ]))
    # lum.dtl line 2 = number of tables; Osu_1hru declares 53 but holds 55, so tables at the end
    # (ours included) would never be read: write the true count
    L = _rows(d / "lum.dtl")
    n = sum(1 for i, l in enumerate(L) if i > 2 and L[i - 1].strip().lower().startswith("name")
            and len(l.split()) >= 4)
    L[1] = str(n)
    (d / "lum.dtl").write_text("\n".join(L) + "\n")
    set_print_daily(d, objects=("hru_wb", "aquifer", "water_allo", "reservoir"))


def _sources(keep: float, srcs: str | None) -> list[tuple]:
    """(name, typ, num, const_min, frac, comp) for each source of the place of use"""
    res = ("res01", "res", 1, keep, 1.0, "n")
    if srcs == "backup":       # reservoir first; the well takes over what the reservoir did not deliver
        return [res, ("well1", "aqu", 1, 100.0, 0.0, "y")]
    if srcs == "split":        # fixed shares: 70 % reservoir, 30 % well
        return [("res01", "res", 1, keep, 0.7, "n"), ("well1", "aqu", 1, 100.0, 0.3, "n")]
    return [res]


def write_pou(d: Path, keep: float, srcs: str | None = None) -> None:
    src = _sources(keep, srcs)
    (d / "water_hru_irr.wal").write_text(
        "water_hru_irr.wal: shared reservoir test\n"
        "1\n"
        "name hrus\n"
        "res_area 2\n"
        "1 pad_irr_r\n"
        "2 irr_upl\n")
    # POD line: pp num name typ typ_num conv_typ conv_num dtbl_min const_min dtbl_wdraw ann_max frac comp
    #   const_min: reservoir = fraction of principal volume kept; aquifer = max water-table depth (m)
    pods = "".join(f"{i} {i} {n} {t} {k} pipe 0 null {cm:.2f} null 1.0e6 {fr:.2f} {cp}\n"
                   for i, (n, t, k, cm, fr, cp) in enumerate(src, start=1))
    (d / "place_of_use.wro").write_text(
        "place_of_use.wro: shared reservoir test\n"
        "1\n"
        "id name typ typ_num pods pors dtbl_mx rate_max dtbl_pod_fr dtbl_por_fr\n"
        f"1 res_area irr 1 {len(src)} 0 null 0.100000 null null\n" + pods)
    # POD file: num name typ typ_num pous pou_num pou_name pod_num typ typ_num right
    (d / "point_of_diver.wro").write_text(
        "point_of_diver.wro: shared reservoir test\n"
        f"{len(src)}\n"
        "num name typ typ_num pous pou_num pou_name pod_num typ typ_num right\n"
        + "".join(f"{i} {n} {t} {k} 1 1 res_area {i} irr 1 senior\n"
                  for i, (n, t, k, cm, fr, cp) in enumerate(src, start=1)))
    _set_cio(d, "water_rights", ["place_of_use.wro", "point_of_diver.wro", "null"])


def write_w620(d: Path, keep: float, srcs: str | None = None) -> None:
    # source record: typ num conv_typ conv_num dtbl_lim wdraw_lim frac comp
    #   wdraw_lim: reservoir = fraction of principal volume kept; aquifer = max water-table depth (m), 0 = none
    if srcs == "backup":
        rec, n = f"res 1 null 0 null {keep:.2f} 1.0 n  aqu 1 null 0 null 0 0.0 y", 2
    elif srcs == "split":
        rec, n = f"res 1 null 0 null {keep:.2f} 0.7 n  aqu 1 null 0 null 0 0.3 n", 2
    else:
        rec, n = f"res 1 null 0 null {keep:.2f} 1.0 n", 1
    (d / "water_allocation.wro").write_text(
        "water_allocation.wro: shared reservoir test (62.0.0 format)\n"
        "1\n"
        "name rule_typ trn_obs\n"
        "res_area high_right_first 2\n"
        "num trn_typ trn_typ_name amount right src_num dtbl_src "
        "src_typ src_num conv_typ conv_num dtbl_lim wdraw_lim frac comp ... rcv_typ rcv_num rcv_frac\n"
        f"1 dtbl_lum pad_irr_r 0 sr {n} null {rec} hru 1 0\n"
        f"2 dtbl_lum irr_upl 0 sr {n} null {rec} hru 2 0\n")
    _set_cio(d, "water_rights", ["water_allocation.wro", "null", "null"])


def build(ref: Path, out: Path) -> None:
    if not (ref / "file.cio").is_file():
        sys.exit(f"--ref {ref} is not a SWAT+ model folder")
    out.mkdir(parents=True, exist_ok=True)
    for name, cfg in RUNS.items():
        d = out / name
        if d.exists():
            shutil.rmtree(d)
        build_model(ref, d)
        if cfg["wallo"] == "pou":
            write_pou(d, cfg["keep"], cfg.get("srcs"))
        elif cfg["wallo"] == "w620":
            write_w620(d, cfg["keep"], cfg.get("srcs"))
        print(f"built {d}")


def run(out: Path, exe_old: Path | None, exe_new: Path, timeout: int) -> None:
    for name, cfg in RUNS.items():
        exe = exe_old if cfg["exe"] == "old" else exe_new
        if exe is None:
            print(f"skipping {name} (no --exe-old)")
            continue
        if not exe.is_file():
            sys.exit(f"exe not found: {exe}")
        d = out / name
        for f in d.glob("*.txt"):
            if f.name.endswith(("_day.txt", "_mon.txt", "_yr.txt", "_aa.txt")):
                f.unlink()
        print(f"running {name} with {exe.name} ...", flush=True)
        with open(d / "run.log", "w") as log:
            rc = subprocess.run([str(exe.resolve())], cwd=d, stdout=log, stderr=subprocess.STDOUT,
                                timeout=timeout).returncode
        print(f"  exit code {rc}")
        if rc != 0:
            print("    | " + "\n    | ".join((d / "run.log").read_text(errors="ignore").splitlines()[-5:]))


# ---------------------------------------------------------------- results
def irr_by_hru(d: Path) -> dict[int, float]:
    """total irrigation (mm) per HRU over the printed years, from hru_wb_yr.txt"""
    tot: dict[int, float] = {}
    for r in read_swat_table(d / "hru_wb_yr.txt"):
        tot[int(r["unit"])] = tot.get(int(r["unit"]), 0.) + float(r["irr"])
    return tot


def paddy_events(d: Path) -> int:
    """native (unlimited) paddy fills written to mgt_out.txt"""
    p = d / "mgt_out.txt"
    return sum(1 for l in p.read_text(errors="ignore").splitlines() if "PADDY IRRIGATION" in l) if p.exists() else 0


def res_rows(d: Path) -> list[dict]:
    return read_swat_table(d / "reservoir_day.txt")


def summary(out: Path) -> list[dict]:
    rows = []
    for name in RUNS:
        d = out / name
        if not (d / "hru_wb_yr.txt").exists():
            continue
        irr = irr_by_hru(d)
        pw = read_pw_day(d / "paddy_wallo_day.txt") if (d / "paddy_wallo_day.txt").exists() else []
        deliv = {1: 0., 2: 0.}
        dmd_days_short = 0
        for r in pw:
            deliv[int(r["hru"])] = deliv.get(int(r["hru"]), 0.) + float(r["deliv_m3"])
            if float(r["demand_m3"]) > float(r["deliv_m3"]) + 1e-3:
                dmd_days_short += 1
        rr = res_rows(d)
        rows.append({
            "run": name, "paddy_irr_mm": round(irr.get(1, 0.), 1), "upland_irr_mm": round(irr.get(2, 0.), 1),
            "paddy_unlimited_fills": paddy_events(d),
            "alloc_paddy_m3": round(deliv[1]), "alloc_upland_m3": round(deliv[2]),
            "hru_days_short": dmd_days_short,
            "res_stor_end_m3": round(float(rr[-1][_res_vol_key(rr[0])])) if rr else None,
        })
    return rows


def _res_vol_key(row: dict) -> str:
    for k in ("flo_stor", "stor", "vol"):
        if k in row:
            return k
    return next(k for k in row if "stor" in k or k.startswith("vol"))


def pou_sources(d: Path) -> list[dict]:
    """62.0.1 water_allo_day.txt: per day, the place of use (duty, delivered) and each POD
    (duty, delivered). Layout: one 'POU' line, then one 'POD <n> duty deliv ...' line per source."""
    days, cur = [], None
    p = d / "water_allo_day.txt"
    if not p.exists():
        return days
    with open(p, errors="ignore") as fh:
        for l in fh:
            t = l.split()
            if "POU" in t and len(t) >= 8 and t[0].isdigit():
                cur = {"yr": int(t[3]), "jday": int(t[0]), "duty": float(t[-2]), "deliv": float(t[-1]), "pod": {}}
                days.append(cur)
            elif t[:1] == ["POD"] and cur is not None:
                cur["pod"][int(t[1])] = (float(t[2]), float(t[3]))
    return days


def w620_sources(d: Path) -> dict[str, float]:
    """62.0.0 wallo620_day.txt: total withdrawn per source type"""
    tot: dict[str, float] = {}
    p = d / "wallo620_day.txt"
    if p.exists():
        for l in p.read_text(errors="ignore").splitlines()[1:]:
            t = l.split()
            for i, v in enumerate(t):
                if v in ("res", "aqu", "cha", "unl") and i + 3 < len(t):
                    tot[v] = tot.get(v, 0.) + float(t[i + 3])
    return tot


def check(out: Path) -> int:
    fails = 0

    def ok(cond: bool, msg: str) -> None:
        nonlocal fails
        print(("PASS  " if cond else "FAIL  ") + msg)
        fails += 0 if cond else 1

    for name in RUNS:
        d = out / name
        if (d / "run.log").exists():
            fin = len(read_swat_table(d / "hru_wb_yr.txt")) > 0
            if name.endswith("_old") and (name.startswith("on") or name.startswith("d_")):
                log = (d / "run.log").read_text(errors="ignore")
                print(("INFO  " if not fin else "PASS  ") + f"T0 {name}: 62.0.1 with water allocation on "
                      + ("finished" if fin else "STOPPED: " + next((l.strip() for l in log.splitlines()
                         if "signal" in l or "error" in l.lower()), "see run.log")))
                continue
            ok(fin, f"T0 {name}: run finished")
    o, n = out / "off_old", out / "off_new"
    if (o / "hru_wb_yr.txt").exists() and (n / "hru_wb_yr.txt").exists():
        for f in ("hru_wb_day.txt", "reservoir_day.txt", "aquifer_day.txt", "hru_wb_yr.txt"):
            if (o / f).exists():
                ok(_rows(o / f)[1:] == _rows(n / f)[1:], f"T1 allocation off: v0.13 identical to 62.0.1 ({f})")

    s = {r["run"]: r for r in summary(out)}
    if "on_new" in s:
        r = s["on_new"]
        ok(r["paddy_unlimited_fills"] == 0, f"T2 on_new: no unlimited paddy fills ({r['paddy_unlimited_fills']})")
        ok(r["alloc_paddy_m3"] > 0, f"T2 on_new: paddy water from the reservoir ({r['alloc_paddy_m3']:,} m3)")
        ok(r["alloc_upland_m3"] > 0, f"T2 on_new: upland water from the same reservoir ({r['alloc_upland_m3']:,} m3)")
        ok(r["upland_irr_mm"] > 0, f"T2 on_new: upland crop irrigated ({r['upland_irr_mm']} mm)")
        # daily withdrawal from the reservoir = sum of deliveries to both HRUs
        d = out / "on_new"
        wa = read_swat_table(d / "water_allo_day.txt") if (d / "water_allo_day.txt").exists() else []
        pw = read_pw_day(d / "paddy_wallo_day.txt")
        dl: dict[tuple, float] = {}
        for x in pw:
            key = (int(x["yr"]), int(x["jday"]))
            dl[key] = dl.get(key, 0.) + float(x["deliv_m3"])
        ok(sum(dl.values()) > 0, f"T3 on_new: total delivered {sum(dl.values()):,.0f} m3 to the two HRUs")
        # no more delivered than asked
        over = sum(1 for x in pw if float(x["deliv_m3"]) > float(x["demand_m3"]) + 1e-3)
        ok(over == 0, f"T3 on_new: delivery never above demand ({over} rows)")
        # reservoir lower than without allocation
        ro, rn = res_rows(out / "off_new"), res_rows(d)
        if ro and rn:
            k = _res_vol_key(ro[0])
            lower = sum(1 for a, b in zip(ro, rn) if float(b[k]) < float(a[k]) - 1e-3)
            ok(lower > 0, f"T4 on_new: reservoir lower than with allocation off on {lower} of {len(rn)} days")
    if "on_w620" in s:
        r = s["on_w620"]
        ok(r["paddy_unlimited_fills"] == 0, f"T5 on_w620 (62.0.0 design): no unlimited paddy fills")
        ok(r["upland_irr_mm"] > 0 and r["paddy_irr_mm"] > 0,
           f"T5 on_w620: paddy {r['paddy_irr_mm']} mm and upland {r['upland_irr_mm']} mm from the reservoir")
    if "short_new" in s and "on_new" in s:
        a, b = s["short_new"], s["on_new"]
        ok(a["paddy_irr_mm"] + a["upland_irr_mm"] < b["paddy_irr_mm"] + b["upland_irr_mm"],
           f"T6 short_new: less water when the reservoir keeps 60 % "
           f"({a['paddy_irr_mm'] + a['upland_irr_mm']:.0f} vs {b['paddy_irr_mm'] + b['upland_irr_mm']:.0f} mm)")
        ok(a["hru_days_short"] > 0, f"T6 short_new: unmet demand on {a['hru_days_short']} HRU-days")


    # ---- D: reservoir + well
    WELL_MIN = 1.0      # m3/day: below this a "delivery" is rounding noise
    if "d_backup_new" in s:
        days = pou_sources(out / "d_backup_new")
        res = sum(x["pod"].get(1, (0, 0))[1] for x in days)
        well = sum(x["pod"].get(2, (0, 0))[1] for x in days)
        used = [x for x in days if x["pod"].get(2, (0, 0))[1] > WELL_MIN]
        wrong = [x for x in used if x["pod"][1][1] >= x["pod"][1][0] - WELL_MIN]
        ok(well > 0, f"D1 d_backup_new: the well (backup) delivers water ({well:,.0f} m3 on {len(used)} days)")
        ok(len(wrong) == 0, f"D1 d_backup_new: the well delivers only on days the reservoir is short ({len(wrong)} other days)")
        gap = max((abs(x["deliv"] - sum(v[1] for v in x["pod"].values())) for x in days), default=0.)
        ok(gap < 1.0, f"D2 d_backup_new: delivered = reservoir + well every day (largest gap {gap:.3f} m3)")
        pw = sum(r["alloc_paddy_m3"] + r["alloc_upland_m3"] for r in [s["d_backup_new"]])
        ok(abs(pw - (res + well)) < 0.001 * (res + well) + 1.,
           f"D2 d_backup_new: water given to the HRUs {pw:,.0f} m3 = reservoir {res:,.0f} + well {well:,.0f} m3")
        if "short_new" in s:
            a, b = s["d_backup_new"], s["short_new"]
            ok(a["paddy_irr_mm"] + a["upland_irr_mm"] > b["paddy_irr_mm"] + b["upland_irr_mm"],
               f"D3 backup gives more water than the reservoir alone "
               f"({a['paddy_irr_mm'] + a['upland_irr_mm']:.0f} vs {b['paddy_irr_mm'] + b['upland_irr_mm']:.0f} mm)")
            ok(a["hru_days_short"] < b["hru_days_short"],
               f"D3 fewer HRU-days short with the well ({a['hru_days_short']} vs {b['hru_days_short']})")
        ao, ab = read_swat_table(out / "off_new" / "aquifer_yr.txt"), read_swat_table(out / "d_backup_new" / "aquifer_yr.txt")
        if ao and ab:
            k = "stor" if "stor" in ao[-1] else next(c for c in ao[-1] if c.startswith("stor"))
            low = sum(1 for x, y in zip(ao, ab) if float(y[k]) < float(x[k]) - 1e-3)
            ok(low > 0, f"D4 d_backup_new: aquifer lower than with allocation off in {low} of {len(ab)} years")
    if "d_split_new" in s:
        days = pou_sources(out / "d_split_new")
        res = sum(x["pod"].get(1, (0, 0))[1] for x in days)
        well = sum(x["pod"].get(2, (0, 0))[1] for x in days)
        share = well / (res + well) if res + well > 0 else 0.
        ok(0.25 <= share <= 0.35, f"D5 d_split_new: the well gives {100 * share:.1f} % (set 30 %): "
           f"reservoir {res:,.0f}, well {well:,.0f} m3")
    if "d_backup_w620" in s:
        t = w620_sources(out / "d_backup_w620")
        ok(t.get("aqu", 0.) > 0, f"D6 d_backup_w620 (62.0.0 design): the well delivers too "
           f"(reservoir {t.get('res', 0.):,.0f}, well {t.get('aqu', 0.):,.0f} m3)")

    print("\nSummary (printed years):")
    cols = ["run", "paddy_irr_mm", "upland_irr_mm", "paddy_unlimited_fills", "alloc_paddy_m3",
            "alloc_upland_m3", "hru_days_short", "res_stor_end_m3"]
    print("  ".join(f"{c:>20}" for c in cols))
    for r in s.values():
        print("  ".join(f"{str(r[c]):>20}" for c in cols))
    import csv
    with open(out / "shared_reservoir_summary.csv", "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=cols)
        w.writeheader()
        w.writerows(s.values())
    print(f"\n{fails} FAIL" + ("" if fails else "  -> all checks passed"))
    return 1 if fails else 0


def plot(out: Path, fig: Path) -> None:
    import datetime as dt
    import itertools
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    import matplotlib.dates as mdates

    fig.mkdir(parents=True, exist_ok=True)
    plt.rcParams.update({"font.size": 9, "axes.spines.top": False, "axes.spines.right": False})
    st = {"off_old": ("62.0.1, allocation off", "#888888", "-"),
          "on_old": ("62.0.1, allocation on", "#d62728", "--"),
          "on_new": ("v0.13, allocation on (62.0.1 design)", "#1f77b4", "-"),
          "on_w620": ("v0.13, allocation on (62.0.0 design)", "#17becf", ":"),
          "short_new": ("v0.13, reservoir keeps 60 %", "#ff7f0e", "-")}

    def day(r):
        return dt.date(int(r["yr"]), 1, 1) + dt.timedelta(days=int(r["jday"]) - 1)

    f, axs = plt.subplots(3, 1, figsize=(7.5, 8.4))
    for hru, ax, title in ((1, axs[0], "(a) Paddy (HRU 1): cumulative irrigation"),
                           (2, axs[1], "(b) Upland crop (HRU 2): cumulative irrigation")):
        for name, (lab, c, ls) in st.items():
            p = out / name / "hru_wb_day.txt"
            if name == "on_old" or not p.exists():
                continue
            rows = [r for r in read_swat_table(p) if int(r["unit"]) == hru]
            ax.plot([day(r) for r in rows], list(itertools.accumulate(float(r["irr"]) for r in rows)),
                    color=c, ls=ls, lw=1.5, label=lab)
        ax.set_ylabel("mm")
        ax.set_title(title, loc="left", fontsize=9)
        ax.xaxis.set_major_locator(mdates.YearLocator(2))
        ax.xaxis.set_major_formatter(mdates.DateFormatter("%Y"))
    axs[0].legend(frameon=False, fontsize=7, loc="upper left")
    log = (out / "on_old" / "run.log")
    if log.exists() and not read_swat_table(out / "on_old" / "hru_wb_yr.txt"):
        axs[1].text(0.02, 0.62, "62.0.1 with water allocation on: stops on day 1\n"
                    "(segmentation fault in wallo_start_day), so no line",
                    transform=axs[1].transAxes, fontsize=7.5, color="#d62728")
    axs[1].text(0.02, 0.40, "62.0.1 allocation off: upland gets nothing\n(irr_demand only asks for water)",
                transform=axs[1].transAxes, fontsize=7.5, color="#666666")

    # (c) reservoir storage in the year with the largest drawdown
    base = res_rows(out / "off_new")
    on = res_rows(out / "on_new")
    if base and on:
        k = _res_vol_key(base[0])
        gap: dict[int, float] = {}
        for a_, b_ in zip(base, on):
            y = int(a_["yr"])
            gap[y] = max(gap.get(y, 0.), float(a_[k]) - float(b_[k]))
        yr = max(gap, key=gap.get)
        for name in ("off_new", "on_new", "on_w620", "short_new"):
            rr = [r for r in res_rows(out / name) if int(r["yr"]) == yr]
            if rr:
                lab, c, ls = st.get(name, ("v0.13, allocation off", "#888888", "-")) if name != "off_new" \
                    else ("allocation off (62.0.1 = v0.13)", "#888888", "-")
                axs[2].plot([day(r) for r in rr], [float(r[k]) for r in rr], color=c, ls=ls, lw=1.4, label=lab)
        axs[2].axhline(0.10 * RES_PVOL_HAM * 1e4, color="#1f77b4", lw=0.7, ls=(0, (2, 2)))
        axs[2].axhline(0.60 * RES_PVOL_HAM * 1e4, color="#ff7f0e", lw=0.7, ls=(0, (2, 2)))
        axs[2].text(day(on[0]).replace(year=yr), 0.60 * RES_PVOL_HAM * 1e4 * 1.04, "60 % reserve", fontsize=7, color="#ff7f0e")
        axs[2].text(day(on[0]).replace(year=yr), 0.10 * RES_PVOL_HAM * 1e4 * 1.3, "10 % reserve", fontsize=7, color="#1f77b4")
        axs[2].set_ylabel("m3")
        axs[2].set_title(f"(c) Reservoir storage in {yr}: drawn down by both HRUs, then refilled by rain",
                         loc="left", fontsize=9)
        axs[2].xaxis.set_major_formatter(mdates.DateFormatter("%b"))
        axs[2].legend(frameon=False, fontsize=7, loc="lower right")
        axs[2].text(0.02, 0.03, "below the reserve no water is withdrawn; evaporation and seepage go on",
                    transform=axs[2].transAxes, fontsize=7, color="#666666")
    axs[2].text(0.0, -0.2, "Sources: hru_wb_day.txt (irr), reservoir_day.txt (flo_stor); "
                "model: refdata/Osu_1hru + upland HRU + reservoir (principal volume 30,000 m3)",
                transform=axs[2].transAxes, fontsize=7, color="#666666")
    f.suptitle("Paddy and upland crop irrigated from one reservoir: SWAT+ 62.0.1 vs v0.13",
               x=0.01, ha="left", fontsize=10)
    f.tight_layout()
    f.savefig(fig / "shared_reservoir.png", dpi=150)
    print(f"wrote {fig / 'shared_reservoir.png'}")
    plot_d(out, fig)


def plot_d(out: Path, fig: Path) -> None:
    """Test D: reservoir + well. (a) daily water by source in the year the well works most,
    (b) reservoir storage that year, (c) aquifer storage, all years."""
    import datetime as dt
    import matplotlib.pyplot as plt
    import matplotlib.dates as mdates
    days = pou_sources(out / "d_backup_new")
    if not days:
        return
    well_by_yr: dict[int, float] = {}
    for x in days:
        well_by_yr[x["yr"]] = well_by_yr.get(x["yr"], 0.) + x["pod"].get(2, (0, 0))[1]
    yr = max(well_by_yr, key=well_by_yr.get)

    def day(y, j):
        return dt.date(y, 1, 1) + dt.timedelta(days=j - 1)
    sel = [x for x in days if x["yr"] == yr and 120 <= x["jday"] <= 300]
    dd = [day(x["yr"], x["jday"]) for x in sel]
    res = [x["pod"].get(1, (0, 0))[1] for x in sel]
    well = [x["pod"].get(2, (0, 0))[1] for x in sel]
    f, axs = plt.subplots(3, 1, figsize=(7.5, 8.4))
    axs[0].bar(dd, res, width=1.0, color="#1f77b4", label="from the reservoir")
    axs[0].bar(dd, well, bottom=res, width=1.0, color="#8c564b", label="from the well (backup)")
    axs[0].set_ylabel("m3 per day")
    axs[0].set_title(f"(a) {yr}: water delivered to the paddy and the upland crop, by source", loc="left", fontsize=9)
    axs[0].xaxis.set_major_formatter(mdates.DateFormatter("%b"))
    axs[0].legend(frameon=False, fontsize=7, loc="upper right")
    k = None
    for name, lab, c in (("short_new", "reservoir only (keeps 60 %)", "#ff7f0e"),
                         ("d_backup_new", "reservoir + well backup", "#1f77b4")):
        rr = [r for r in res_rows(out / name) if int(r["yr"]) == yr and 120 <= int(r["jday"]) <= 300]
        if rr:
            k = _res_vol_key(rr[0])
            axs[1].plot([day(int(r["yr"]), int(r["jday"])) for r in rr], [float(r[k]) for r in rr], color=c, lw=1.4, label=lab)
    axs[1].axhline(0.60 * RES_PVOL_HAM * 1e4, color="#888888", lw=0.7, ls=(0, (2, 2)))
    axs[1].text(dd[-1], 0.60 * RES_PVOL_HAM * 1e4 * 1.03, "60 % reserve", fontsize=7, color="#666666", ha="right")
    axs[1].set_ylabel("m3")
    axs[1].set_title(f"(b) {yr}: reservoir storage; when it reaches the reserve, the well takes over", loc="left", fontsize=9)
    axs[1].xaxis.set_major_formatter(mdates.DateFormatter("%b"))
    axs[1].legend(frameon=False, fontsize=7, loc="upper left", bbox_to_anchor=(0.0, 0.9))
    for name, lab, c, ls in (("off_new", "allocation off", "#888888", "-"),
                             ("d_backup_new", "reservoir + well backup", "#8c564b", "-"),
                             ("d_split_new", "fixed shares 70 % reservoir / 30 % well", "#bcbd22", "--")):
        p = out / name / "aquifer_day.txt"
        if p.exists():
            rows = read_swat_table(p)
            kk = "stor" if "stor" in rows[0] else next(c2 for c2 in rows[0] if c2.startswith("stor"))
            axs[2].plot([day(int(r["yr"]), int(r["jday"])) for r in rows], [float(r[kk]) for r in rows],
                        color=c, ls=ls, lw=1.2, label=lab)
    axs[2].set_ylabel("mm")
    axs[2].set_title("(c) Aquifer storage: the well draws it down, then rain refills it", loc="left", fontsize=9)
    axs[2].xaxis.set_major_locator(mdates.YearLocator(2))
    axs[2].xaxis.set_major_formatter(mdates.DateFormatter("%Y"))
    axs[2].legend(frameon=False, fontsize=7, loc="lower left")
    axs[2].text(0.0, -0.2, "Sources: water_allo_day.txt (POD 1 reservoir, POD 2 well), reservoir_day.txt, aquifer_day.txt",
                transform=axs[2].transAxes, fontsize=7, color="#666666")
    f.suptitle("Test D: one reservoir and one well serving a paddy and an upland crop (v0.13)",
               x=0.01, ha="left", fontsize=10)
    f.tight_layout()
    f.savefig(fig / "two_sources.png", dpi=150)
    print(f"wrote {fig / 'two_sources.png'}")


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    b = sub.add_parser("build"); b.add_argument("--ref", type=Path, required=True); b.add_argument("--out", type=Path, default=Path("shared"))
    r = sub.add_parser("run"); r.add_argument("--out", type=Path, default=Path("shared"))
    r.add_argument("--exe-old", type=Path); r.add_argument("--exe-new", type=Path, required=True)
    r.add_argument("--timeout", type=int, default=1800)
    k = sub.add_parser("check"); k.add_argument("--out", type=Path, default=Path("shared"))
    v = sub.add_parser("save"); v.add_argument("--out", type=Path, default=Path("shared")); v.add_argument("--dest", type=Path, required=True)
    p = sub.add_parser("plot"); p.add_argument("--out", type=Path, default=Path("shared")); p.add_argument("--fig", type=Path, default=Path("figures"))
    a = ap.parse_args()
    if a.cmd == "build":
        build(a.ref, a.out)
    elif a.cmd == "run":
        run(a.out, a.exe_old, a.exe_new, a.timeout)
    elif a.cmd == "check":
        sys.exit(check(a.out))
    elif a.cmd == "save":
        save(a.out, a.dest, RUNS)
    else:
        plot(a.out, a.fig)


if __name__ == "__main__":
    main()
