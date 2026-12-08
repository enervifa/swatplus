# Paddy rice working 62.0.1 water allocation (POU/POD design) and 62.0.0 water allocation (transfer-object design). in SWAT+ (v0.13)

Base: SWAT+ **62.0.1** (tag `62.0.1`, commit `6f51536`). Full diff:
[`62.0.1...paddy-wallo-v0.13`](https://github.com/enervifa/swatplus/compare/62.0.1...paddy-wallo-v0.13).

v0.13 = v0.12 + one fix in `wallo_withdraw.f90` (backup water sources, found by test D).

Comments description:

| Comment in the code | Meaning |
|---|---|
| `paddy-wallo bridge (Hn)` | a hook that connects paddies and other irrigated HRUs to water allocation; `n` is the step in the figure below |
| `paddy-wallo bridge` (no number) | a related change in the reservoir demand record |
| `paddy-wallo fix` / `paddy-wallo patch` | a small fix found while testing (not part of the bridge itself); `paddy-wallo fix (comp)` = backup sources (v0.13) |
| `620 fix n` | a fix to the 62.0.0 water allocation code ported in `wallo620_module.f90` |

Where the bridge runs in one simulated day and conceptualisation of changes:

![Where the bridge runs in one simulated day](figures/bridge_code_flow.png)

## The idea:

A **served HRU** (listed in an irrigation place of use, or the receiver of a 62.0.0 transfer) only
**reports** its demand. Water allocation **withdraws once** from the source, then the bridge **shares**
the water among the HRUs by demand. Paddies and upland crops use the same path allowing to generate rotation scenarios in Arapey catchment (Uruguay project).

Concept:
![One gate for all irrigation water](figures/concept_one_gate.png)

## New files

| File | What it holds |
|---|---|
| `src/paddy_wallo_core.f90` | Only helpers with no SWAT+ dependencies (unit-testable): paddy ponding demand (`pw_paddy_demand_m3`), sharing water by demand with an optional paddies-first rule (`pw_share`), m³ → applied/runoff mm (`pw_to_mm`). |
| `src/paddy_wallo_module.f90` | The bridge: which HRUs are served and which are paddies (`paddy_wallo_init`), start-of-day reset and carry-over (`paddy_wallo_start_of_day`), demand per HRU and per place of use (`pw_hru_demand_m3`, `paddy_wallo_pou_demand`), sharing delivered water (`paddy_wallo_distribute`), "HRU already ran today" flag (`paddy_wallo_hru_done`), reservoir demand record for intakes downstream of a dam (`pw_res_demand_add`), daily output `paddy_wallo_day.txt` (`paddy_wallo_write_day`). |
| `src/wallo620_module.f90` | The 62.0.0 water allocation design (transfer objects in `water_allocation.wro`) ported into 62.0.1 and connected to the bridge. Used when `file.cio` names a file containing `water_allocation`. Daily output `wallo620_day.txt`. Seven fixes to the 62.0.0 code, marked `620 fix 1`–`620 fix 7`. |

## Changed files, in the order they run

### 0. Once, at model start

| File | Label | Change |
|---|---|---|
| `src/main.f90.in` | H0 | Reads the 62.0.0 file (`w620_read`) when `file.cio` names `water_allocation.wro`, otherwise the 62.0.1 POU/POD files; then `paddy_wallo_init` and `w620_link_bridge` mark the served HRUs. |
| `src/water_allocation_read.f90` | H6c | Reads the POU/POD files only when they exist and are named (the old test `.not. i_exist .or.` tried to read missing files). The 5th field of a POD line is now read as the object number (`typ_num`), not into `num` again. |

### 1. Start of each day

| File | Label | Change |
|---|---|---|
| `src/time_control.f90` | H1 | `paddy_wallo_start_of_day` replaces the four lines that zeroed `irrig(:)`: demand/applied/runoff are still zeroed, but the irrigation **efficiency is kept** (62.0.1 set it to 0 every day, so `irrp` paddies got 0 mm after day 1), and water delivered after an HRU ran yesterday is applied today. Then `w620_start_day` for the 62.0.0 design. |
| `src/wallo_start_day.f90` | H2, H9 | Duties are set **before** any source is served. Irrigation POU demand = sum of the demands of its HRUs (`paddy_wallo_pou_demand`); 62.0.1 summed them with a unit error and the wrong HRU index and then overwrote the sum with `rate_max × 86400`. `rate_max` is now a cap (≤ 0 = no cap). Reservoir and aquifer PODs are served here, from yesterday's storage, so the water is in the HRU before it runs. |

### 2. Water is taken from sources and shared

| File | Label | Change |
|---|---|---|
| `src/wallo_control.f90` | H6a | POU numbers and POD positions taken consistently from `pod(ipod)%pou(:)` (62.0.1 used a loop position as a POU number); compensation calls `wallo_withdraw` with the right POD and position; each POU is delivered **once per day**. |
| `src/wallo_withdraw.f90` | H6b, fix (comp) | POU/POD indices looked up before they are used; the unlimited source no longer applies the source fraction twice; aquifer outflow computed **before** storage is reduced; delivered total summed from the right variable (`poud_met`, one line). **v0.13:** a backup source (`comp y`) supplies what the place of use still lacks (total duty − total delivery); 62.0.1 used the backup's own duty − own delivery, which is 0, so a backup never delivered water. |
| `src/wallo_pou_deliv.f90` | H5 | The irrigation loop (stale HRU index, `irrig(j)%applied` never set) is replaced by one call to `paddy_wallo_distribute`. |

### 3. Each HRU runs

| File | Label | Change |
|---|---|---|
| `src/actions.f90` | H4 | For a served HRU, `irrigate`, `irr_demand` and `irr_wallo` (restored from 62.0.0) only **request** water, with the efficiency of their `irr.ops` entry; `irrigate` fires at most once a day and keeps its yearly limit. `irr_demand` with `ponding` counts water already delivered today without changing the pond (62.0.1 added it to the pond a second time). `res_irr_dmd` accepts `ponding` and **adds** every HRU's demand to the reservoir record (62.0.1 kept only the last HRU). `GRAZE` lines written to `mgt_out.txt` again (`paddy-wallo patch`). |
| `src/wet_irrp.f90` | H7 | A served paddy reports its ponding deficit and returns: no direct withdrawal from channel, reservoir or aquifer. |
| `src/mgt_sched.f90` | H8 | `irrp` on a served HRU takes its source from water allocation. Warnings in `diagnostics.out`: `op3` is both the source id and the target depth; `op3 = 0` switches paddy irrigation off; a dated `irrm` on a served HRU still uses an unlimited source. |
| `src/hru_control.f90` | H3, H7 | Marks the HRU as done for today (`paddy_wallo_hru_done`): water delivered later in the day is carried to tomorrow. |

### 4. Reservoirs, aquifers and channels are routed

| File | Label | Change |
|---|---|---|
| `src/res_control.f90` | H9 | Skips a reservoir POD already served at the start of the day. Today's irrigation demand is read **per reservoir and per day** (62.0.1 used one tracker shared by all reservoirs). |
| `src/reservoir_module.f90` | — | New field `irrig_day` (the day the demand record belongs to). |
| `src/aqu_1d_control.f90` | H9 | Skips an aquifer POD already served at the start of the day. `paddy-wallo fix`: a tiny aquifer NO3 stock is set to 0 instead of underflowing when `hl_no3n = 0`. |
| `src/sd_channel_control3.f90` | — | Runs the 62.0.0 transfers whose source is this channel (`w620_channel`), as the water flows. |

### 5. End of the day

| File | Label | Change |
|---|---|---|
| `src/command.f90` | H10 | Writes `paddy_wallo_day.txt` and `wallo620_day.txt`. |

### Not part of the bridge

| File | Change |
|---|---|
| `src/mgt_newtillmix_cswat0.f90` | Original 62.0.1 crash "allocate already allocated variable mix_org" after a tillage with depth 0: free the array before allocating. Also on its own branch [`fix/mix-org-realloc`](https://github.com/enervifa/swatplus/tree/fix/mix-org-realloc). |
