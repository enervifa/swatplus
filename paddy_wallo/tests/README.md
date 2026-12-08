# Tests of the paddy ↔ water allocation bridge (v0.13)

Every test uses only the models shipped with SWAT+ in `refdata/`, so anyone can rerun it. Two programs
are compared:

- **62.0.1**: the unchanged official SWAT+ (tag `62.0.1`, commit `6f51536`)
- **v0.13**: this branch (tag `paddy-wallo-v0.13` = v0.12 + the backup-source fix found by test D)

Run everything on Windows (results and figures are written into `results/` and `../figures/`):

```powershell
powershell -ExecutionPolicy Bypass -File paddy_wallo\tests\run_tests.ps1              # Osu_1hru only
powershell -ExecutionPolicy Bypass -File paddy_wallo\tests\run_tests.ps1 -WithAmes    # + Ames_sub1 (~20 GB temporary)
```

Without `-ExeOld`, the script builds 62.0.1 once from tag `62.0.1` in a folder next to the clone.
On Linux, run the Python scripts directly (each one has `--help`).

| Folder in `results/` | What is in it |
|---|---|
| `A/` | `check.txt` (test output), `<model>_files.csv` (every output file: size in both runs, identical yes/no), `<model>_62.0.1_vs_v0.13.png`, `basin_wb_yr` of both runs, start and end of both `run.log` |
| `B/` | tests B **and D** (same script): `check.txt`, `shared_reservoir_summary.csv`, `shared_reservoir.png`, `two_sources.png`, one folder per run (see below) |
| `C/` | `check.txt`, `osu_cumulative_irrigation.png`, `osu_source_and_cap.png`, one folder per run (see below) |
| `B/<run>/`, `C/<run>/` | `run_tail.log` (start and end of the run), `hru_wb_yr.txt` (+ `aquifer_yr.txt`, `reservoir_yr.txt`, `diagnostics.out`), `monthly_hru.csv` (per HRU and month: rain, irrigation, ET, runoff, percolation, water delivered by allocation, days with demand, days short), `monthly_source.csv` (per month: reservoir storage at month end, inflow, outflow, evaporation, seepage; aquifer storage) |

The full daily outputs (several MB per run) stay in the run folder on your PC
(default `C:\GitHub\paddy_wallo_test_runs`); only these small files go into the repository.

---

## A. Nothing changes with water allocation off — `compare_versions.py`

| Model | Runs | What is checked | Expected |
|---|---|---|---|
| `refdata/Osu_1hru` (1 paddy HRU, 10 ha, 2010–2023, printed 2013–2023) | as shipped, with 62.0.1 and with v0.13 | every `.txt` output written by the run, line by line from line 2 (line 1 holds the program version and date) | all identical |
| `refdata/Ames_sub1` (12 HRUs, 1975–2020), with `-WithAmes` | as shipped, with 62.0.1 and with v0.13 | same | all identical (≈10 GB of output per run, deleted after the comparison) |

---

## B. Paddy and upland crop from one reservoir — `shared_reservoir_test.py`

The test model is built from `refdata/Osu_1hru`:

| Element | Set-up |
|---|---|
| HRU 1 | the Osu rice paddy (10 ha); decision table `pad_irr_r` (`irrigate`, `ponding`, irr.ops `ponding90`: keeps the pond near 60 mm, May–September, while the weir is up) |
| HRU 2 | a copy of HRU 1 with an upland crop (`agrl`, planted day 130, harvested day 280, no ponding); decision table `irr_upl` (`irr_demand` 25 mm every 7 days while the crop grows) |
| Reservoir 1 | principal volume 30,000 m³ (3 ha-m), emergency 40,000 m³, starts half full; fed by the channel that drains both HRUs and the aquifer; release rule `drawdown_days` |
| Water allocation | one irrigation place of use `res_area` with **both** HRUs, each with its own decision table, from reservoir 1 |

| Run | Program | Water allocation | What is checked | Expected |
|---|---|---|---|---|
| `off_old` | 62.0.1 | off | reference | paddy fills from an unlimited source; the upland crop gets nothing (`irr_demand` only asks) |
| `off_new` | v0.13 | off | identical to `off_old` (daily HRU, reservoir and aquifer files, yearly HRU file) | identical |
| `on_old` | 62.0.1 | on, 62.0.1 files (`place_of_use.wro`, `point_of_diver.wro`, `water_hru_irr.wal`); the reservoir keeps 10 % of its principal volume | does 62.0.1 run with these inputs? | it stops (see `B/on_old/run_tail.log`) |
| `on_new` | v0.13 | as `on_old` | no unlimited paddy fill; paddy **and** upland crop get water from the reservoir; delivery never above demand; reservoir lower than with allocation off | yes |
| `on_w620` | v0.13 | on, 62.0.0 file (`water_allocation.wro`): two `dtbl_lum` transfers from reservoir 1, one per HRU | same as `on_new`, with the 62.0.0 design | about the same water as `on_new` |
| `short_new` | v0.13 | as `on_new`, but the reservoir keeps 60 % of its principal volume | less water in total; unmet demand | yes |

---

## D. Reservoir **and** well for the same HRUs — `shared_reservoir_test.py`

Same model as B (paddy + upland crop + reservoir 1). Now the place of use has **two** points of
diversion: reservoir 1 and a well in aquifer 1 (`aqu 1`, pumping allowed while the water table is less
than 100 m deep). Results are in `results/B/` (the `d_…` folders) and `two_sources.png`.

| Run | Program | Sources | What is checked | Expected |
|---|---|---|---|---|
| `d_backup_old` | 62.0.1 | reservoir (keeps 60 %, `frac 1.0`) + well as **backup** (`frac 0.0`, `comp y`) | does 62.0.1 run? | it stops (as `on_old`) |
| `d_backup_new` | v0.13 | as `d_backup_old` | the well delivers; only on days the reservoir is short; delivered = reservoir + well every day; more water and fewer days short than `short_new` (reservoir only); aquifer lower than with allocation off | yes |
| `d_split_new` | v0.13 | **fixed shares**: reservoir 70 % (keeps 10 %), well 30 % (`comp n`) | the well gives about 30 % of the water | 25–35 % |
| `d_backup_w620` | v0.13 | backup with the 62.0.0 design: one transfer per HRU with two sources (`res 1 … 1.0 n`, `aqu 1 … 0.0 y`) | the well delivers too | yes |

v0.12 fails D1 and D3: the well never delivers, because in `wallo_withdraw.f90` a backup source took
its own duty minus its own delivery (0 for a backup) instead of what the place of use still lacked.
Fixed in v0.13 (`paddy-wallo fix (comp)`); the fix changes no result of tests A, B or C.

---

## C. One paddy, every source type — `paddy_wallo_scenarios.py`

All runs are `refdata/Osu_1hru` with daily output of `hru_wb`, `aquifer` and `water_allo` switched on.

| Run | Program | Water allocation | What is checked | Expected |
|---|---|---|---|---|
| `S0_old` | 62.0.1 | off | reference | — |
| `S0_new` | v0.13 | off | identical to `S0_old`; no `paddy_wallo_day.txt` | identical |
| `S1_unl` | v0.13 | 62.0.1 files, **unlimited** source (`rate_max` 5 m³/s) | the paddy gets the same water as `S0_new` each year; daily accounting in `paddy_wallo_day.txt` (no negative values, delivery ≤ demand, applied mm = m³ / (10 × ha)) | within 1 %; 2015 and 2018 are 2–4 % lower (`KNOWN`: first fill one day later) |
| `S2_aqu` | v0.13 | 62.0.1 files, **aquifer** source | as `S1_unl`; aquifer served at the start of the day (no carry-over); aquifer storage lower than in `S0_new` | yes |
| `S3_cap` | v0.13 | aquifer source **capped** at 0.002 m³/s (172.8 m³/day, ≈1.7 mm/day on 10 ha) | delivery never above the cap; unmet demand; less water than `S1_unl` | yes |
| `S4_w620_unl` | v0.13 | 62.0.0 file, unlimited source | `diagnostics.out` says the 62.0.0 file was read; `wallo620_day.txt` written; same water as `S0_new` | as `S1_unl` |
| `S5_w620_aqu` | v0.13 | 62.0.0 file, aquifer source | as `S4_w620_unl`; aquifer storage lower than in `S0_new` | yes |

---

## Corrections made in the test copies of `refdata/Osu_1hru`

These are quirks of the reference model, not of the bridge; the tests correct them in their own
copies and never change `refdata/`:

- `print.prt`: an extra `hru_cb` line shifts the objects when they are read by position, so the
  `aquifer` switch lands on another object. The tests switch `print.prt` to reading objects by name.
- `lum.dtl`: line 2 says 53 tables, the file holds 55 (plus the 2 added for test B); the count is corrected.
- `agrl_lum` is unused in Osu_1hru and never plants (its table asks for a plant named `crop`), so test B
  uses its own upland schedule `upl_rot`.
- New files written by test B: `reservoir.res` needs an id as first column; in `file.cio` every name is
  followed by a space (`water_allocation.wro` is 20 characters long).
