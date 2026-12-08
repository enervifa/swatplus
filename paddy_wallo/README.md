# Paddy rice working 62.0.1 water allocation (POU/POD design) and 62.0.0 water allocation (transfer-object design). in SWAT+ (v0.13)

This branch lets rice paddies and upland crops take their irrigation water from **water allocation**
in the same SWAT+ run, from the same source (for example one reservoir), each with its own decision
table. In SWAT+ 62.0.1 this is not possible: paddies fill from an unlimited source, and a run with
water allocation switched on stops when the irrigation decision tables first run (see [Tests](#tests)).

- Based on: SWAT+ **62.0.1** (tag `62.0.1`, commit `6f51536`), https://github.com/swat-model/swatplus
- Release: tag [`paddy-wallo-v0.13`](https://github.com/enervifa/swatplus/releases/tag/paddy-wallo-v0.13)
  (v0.12 + a fix for backup water sources found by test D; first release: `paddy-wallo-v0.12`)
- What changed, file by file, with the labels used in the code comments: **[CHANGES.md](CHANGES.md)**
- Status: research code, built with gfortran 13 (Windows and Linux). **Not part of the official SWAT+.**
  Feedback is very welcome as this is a test to work with a intermediate version for Arapey river catchment project in Uruguay.

![One gate for all irrigation water](figures/concept_one_gate.png)

## What it does

- **Served HRUs.** An HRU listed in an irrigation place of use (62.0.1 design) or receiving a transfer
  (62.0.0 design) is *served*: it only reports its demand and never takes water itself.
- **Paddy demand** = ponding deficit: target depth − current depth when the depth is below the
  threshold (from `irrp` or a decision-table `ponding` action), minus today's rain.
- **Upland demand** = what the HRU's decision table asks for (`irr_demand`, `irrigate`, `irr_wallo`).
- **One withdrawal, then sharing.** Water allocation withdraws once from the source (with its limits);
  the bridge shares the water among the HRUs in proportion to demand (option: paddies first), using
  the efficiency and runoff fraction of each action's `irr.ops` entry.
- **Timing.** Reservoir and aquifer sources are served at the start of the day, so the water is in the
  HRU before it runs. Water that arrives after an HRU has run is carried to the next day.
- **Reservoir demand record** (intake on the river below a dam): `res_irr_dmd` adds up every linked
  HRU's demand for the `irr-h06` release rule (Teran et al., 2026); it kept only the last HRU.

The steps of one simulated day, and which routine does what, are in
[CHANGES.md](CHANGES.md#changed-files-in-the-order-they-run).

## Switching it on

The `water_rights` line of `file.cio` selects the design:

| `file.cio` line | Design |
|---|---|
| `water_rights place_of_use.wro point_of_diver.wro null` | 62.0.1 POU/POD files (fixed), plus `water_hru_irr.wal` listing each HRU and its decision table |
| `water_rights water_allocation.wro null` | 62.0.0 transfer objects (`water_allocation.wro`, 62.0.0 format), ported into 62.0.1 |
| `water_rights null null null` | off: results identical to 62.0.1 |

Keep a space between the names on that line: `water_allocation.wro` is 20 characters long and must
not run into the next column (`water_allocation.wronull` is not found).

Example: a paddy (HRU 1) and an upland crop (HRU 2) served from reservoir 1, each with its own
decision table (from `tests/shared_reservoir_test.py`):

`water_hru_irr.wal`
```
water_hru_irr.wal: shared reservoir test
1
name hrus
res_area 2
1 pad_irr_r
2 irr_upl
```
`place_of_use.wro` (the reservoir keeps 10 % of its principal volume: `const_min 0.10`)
```
place_of_use.wro: shared reservoir test
1
id name typ typ_num pods pors dtbl_mx rate_max dtbl_pod_fr dtbl_por_fr
1 res_area irr 1 1 0 null 0.100000 null null
1 1 res01 res 1 pipe 0 null 0.10 null 1.0e6 1.0 n
```
`point_of_diver.wro`
```
point_of_diver.wro: shared reservoir test
1
num name typ typ_num pous pou_num pou_name pod_num typ typ_num right
1 res01 res 1 1 1 res_area 1 irr 1 senior
```

**Two sources, for example a reservoir and a well.** One place of use can have several points of
diversion (`pods 2` in `place_of_use.wro`, one line per source):

- *fixed shares*: `frac 0.7` on the reservoir and `0.3` on the well, `comp n` on both;
- *backup*: `frac 1.0` on the reservoir and `frac 0.0`, `comp y` on the well: the well supplies what
  the reservoir could not deliver that day.

```
1 res_area irr 1 2 0 null 0.100000 null null
1 1 res01 res 1 pipe 0 null 0.60 null 1.0e6 1.00 n
2 2 well1 aqu 1 pipe 0 null 100.00 null 1.0e6 0.00 y
```
An HRU can be in only one place of use (a second listing is ignored, with a warning). Keep `ann_max`
large (`1.0e6`): a source stops when its total for the run reaches it. In the 62.0.0 design, give a
transfer two source records (`src_num 2`), each with its own `frac` and `comp`. Note (as in 62.0.1):
the reservoir minimum `const_min` is checked before a withdrawal, so one large withdrawal can take the
reservoir somewhat below it.

62.0.0 design, supported: transfer types `ave_day`, `div_min`, `div_frac`, `outflo`, `dtbl_con`,
`dtbl_lum`; sources `cha`, `res`, `aqu` (including gwflow), `unl`, `osrc`, `osrc_a`; receivers `hru`,
`cha`, `res`, `aqu`. Not ported (warning in `diagnostics.out`): `wtp`, `use`, `stor`, `can`, `orcv`,
salt/constituent irrigation accounting.

## Rules for the model inputs

- Served HRUs get water **only through decision tables**. A dated `irrm` on a served HRU still uses an
  unlimited source (warning in `diagnostics.out`).
- `irrp`: `op3` is used both as the source object number and as the target ponding depth;
  `op3 = 0` switches paddy irrigation off (warning in `diagnostics.out`).

## New output files

- `paddy_wallo_day.txt`: per served HRU and day: demand, delivered and carried-over water (m³),
  applied and runoff (mm), ponding depth (mm). Demand repeats every day while it is not met, so do not
  sum it: count the days short or sum the delivered water.
- `wallo620_day.txt` (62.0.0 design): per transfer and day: demand, withdrawn, unmet (m³), also per source.


## Tests of irrigation scenarios

All tests use only models shipped with SWAT+ (`refdata/`) and compare this branch (v0.13) with the
unchanged SWAT+ 62.0.1. **Every scenario is explained in [tests/README.md](tests/README.md)**; the test
output, tables, figures and a small copy of every run are in [tests/results/](tests/results/).
One command on Windows runs everything of this test:

```powershell
powershell -ExecutionPolicy Bypass -File paddy_wallo\tests\run_tests.ps1
```

`-ExeNew` defaults to this branch's `build-Release` exe; without `-ExeOld` the script builds SWAT+ 62.0.1
once from tag `62.0.1` in a folder next to the clone. Add `-WithAmes` to include Ames_sub1 (about
20 GB of temporary output). The Python scripts run the same way on Linux.

Results below: Windows, gfortran 13.1 (the same numbers on Linux, gfortran 13.3). Test D: Linux so far.

| Test | Result |
|---|---|
| **A. Water allocation off** (`compare_versions.py`) | `refdata/Osu_1hru`: 39 of 39 output files identical. `refdata/Ames_sub1` (12 HRUs, 1975–2020): 28 of 28 identical (run on Linux) |
| **B. Paddy + upland crop from one reservoir** (`shared_reservoir_test.py`) | 62.0.1 stops; v0.13 serves both HRUs from the reservoir (table below) |
| **C. One paddy, every source type** (`paddy_wallo_scenarios.py`) | unlimited, aquifer and capped aquifer, both designs: all checks pass; 2 years `KNOWN` (below) |
| **D. Reservoir and well for the same HRUs** (`shared_reservoir_test.py`) | backup well and fixed shares, both designs: all checks pass with v0.13 (v0.12: the backup well never delivered) |

**A.** With water allocation off, v0.13 writes exactly the same results as 62.0.1:

![v0.13 vs 62.0.1, water allocation off](figures/Osu_1hru_62.0.1_vs_v0.13.png)

**B.** Osu_1hru plus a second HRU with an upland crop and a 30,000 m³ reservoir fed by the channel.
One place of use serves both HRUs from the reservoir, each with its own decision table (paddy:
`pad_irr_r`, ponding; upland: `irr_upl`, 25 mm every 7 days while the crop grows). 2013–2023:

| Run | Paddy (mm) | Upland (mm) | Unlimited paddy fills | From reservoir (m³) | HRU-days short |
|---|---:|---:|---:|---:|---:|
| 62.0.1, allocation off | 3,064 | 0 | 714 | 0 | 0 |
| v0.13, allocation off | 3,064 | 0 | 714 | 0 | 0 |
| 62.0.1, allocation on | **stops** in May 2010, when the irrigation tables first run* | | | | |
| v0.13, allocation on (62.0.1 design) | 2,922 | 4,991 | 0 | 879,378 | 90 |
| v0.13, allocation on (62.0.0 design) | 2,917 | 4,968 | 0 | 876,215 | 99 |
| v0.13, reservoir keeps 60 % | 2,473 | 4,611 | 0 | 789,798 | 406 |

\* Windows build: `Fortran runtime error: Index '8' of dimension 1 of array 'pcom%dtbl' above upper
bound of 7` (`wallo_start_day` passes the decision-table number where the HRU's table position is
expected). The Linux build has no bounds check and stops with a segmentation fault on day 1.

![Paddy and upland crop from one reservoir](figures/shared_reservoir.png)

**C.** With an unlimited source the paddy gets the same water as the native fill (within 1 % in 9 of
11 years). In 2015 and 2018 it gets 2.0 % and 3.6 % less: the first fill of the season is requested at
the start of the day and arrives one day later than the native fill (reported as `KNOWN`, not as a
failure). With water allocation on, SWAT+ 62.0.1 also stopped in every one-paddy scenario we tried on
Linux (unlimited, aquifer, capped, and the 62.0.0-format file).

![Looking at one paddy, every source type](figures/osu_cumulative_irrigation.png)

![Aquifer source vs reservouir capped source](figures/osu_source_and_cap.png)

**D.** The same two HRUs and reservoir, plus a well (aquifer 1). With the reservoir as main source
(keeping 60 %) and the well as backup, the well supplies 160,406 m³ on 193 days, always when the
reservoir has reached its reserve, and no demand is left unmet (406 HRU-days short with the reservoir
alone). Delivered = reservoir + well on every day. With fixed shares 70/30 the well gives 30.6 %.
The 62.0.0 design gives the same irrigation as the 62.0.1 design (paddy 3,046 mm, upland 5,143 mm).

| Run | Paddy (mm) | Upland (mm) | Reservoir (m³) | Well (m³) | HRU-days short |
|---|---:|---:|---:|---:|---:|
| reservoir only, keeps 60 % (`short_new`) | 2,473 | 4,611 | 789,798 | 0 | 406 |
| reservoir + well backup (`d_backup_new`) | 3,046 | 5,143 | 749,155 | 160,406 | 0 |
| fixed shares 70 / 30 (`d_split_new`) | 3,026 | 5,098 | 626,090 | 276,262 | 25 |
| 62.0.1, reservoir + well (`d_backup_old`) | **stops** (as above) | | | | |

Test D found a bug in the original 62.0.1 code, also present in v0.12: a backup source (`comp y`)
never delivered water (`wallo_withdraw.f90`: the backup asked for its own duty minus its own
delivery, which is 0, instead of what the place of use still lacked). Fixed in v0.13; the fix changes
no result of tests A, B or C. Input files and decision tables are unchanged.

![Reservoir and well](figures/two_sources.png)

## Still some further things to investigate

- Summing all HRU demands per reservoir for `res_irr_dmd` is our reading of the code and of
  Teran et al. (2026). Need to chech weather this is the intended design.
  
- Yearly water allocation totals (`water_allo_yr.txt`) seem not to be reset during skipped years
  (`nyskip`). To confirm, and fix if needed.
  
- `refdata/Osu_1hru`: `print.prt` has an extra `hru_cb` line, so with positional reading the aquifer
  switch lands on another object, and `lum.dtl` declares 53 tables but holds 55. The tests correct
  both in their copies (see [tests/README.md](tests/README.md#corrections-made-in-the-test-copies-of-refdataosu_1hru)).
  

This work is based on the open source SWAT+ model code in its versions  62.0.0 / 62.0.1 water allocation code this work is based
  on.
- Teran et al. (2026), *Geoscientific Model Development* 19, 6879: reservoir irrigation demand and  release design used for the downstream-intake setup.
- This code was drafted with help of AI (Claude, Anthropic); reviewed, built and tested by myself (Eliana).
