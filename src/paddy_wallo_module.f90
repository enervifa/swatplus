!! Copyright (C) 2026 Eliana (The University of Sydney)
!! License: GNU LGPL version 2.1, the same as SWAT+ (see LICENSE in the repository root).
!! Part of a modified version of SWAT+ (https://github.com/swat-model/swatplus).
!! =====================================================================
!! paddy_wallo_module.f90  --  bridge between rice paddies and water
!! allocation (WALLO) in SWAT+ 62.0.1.  Version 0.12.
!!
!! Every irrigated HRU listed in an 'irr' place of use (POU) is "served":
!!   * its daily demand (paddy ponding deficit or upland decision-table
!!     demand) is summed into the POU duty in wallo_start_day;
!!   * water withdrawn from the PODs is shared back to the HRUs here and
!!     written to irrig(j), or carried to the next day if the HRU already ran;
!!   * served HRUs never withdraw water themselves (wet_irrp / irrigate).
!!
!! Pure helpers (pw_paddy_demand_m3, pw_share, pw_to_mm) have no SWAT
!! globals and are unit-tested by tests/fortran/test_paddy_wallo.f90 and
!! mirrored by tests/unit/paddy_wallo_reference.py.
!!
!! Units: m3 for volumes, mm for depths, ha for areas (1 mm x 1 ha = 10 m3)
!! =====================================================================
      module paddy_wallo_module

      use paddy_wallo_core, only : pw_paddy_demand_m3, pw_share, pw_to_mm
      implicit none
      private

      !! ---- switches (could be read from codes.bsn or a small .wal file)
      logical, public :: pw_on          = .false.  !any HRU served at all
      logical, public :: pw_paddy_first = .false.  !paddies filled before uplands
      logical, public :: pw_dmd_gross   = .false.  !paddy demand / (eff*(1-surq))

      !! ---- per-HRU state (dimension = sp_ob%hru)
      logical, allocatable, public :: pw_served(:)     !HRU is in an irr POU
      logical, allocatable, public :: pw_is_paddy(:)   !surf_stor -> wet_dat_c%hyd = 'paddy'
      logical, allocatable, public :: pw_done(:)       !HRU already simulated today
      integer, allocatable, public :: pw_pou_of_hru(:) !POU number serving the HRU
      real,    allocatable, public :: pw_dmd_m3(:)     !today's demand
      real,    allocatable, public :: pw_deliv_m3(:)   !today's delivery
      real,    allocatable, public :: pw_carry_m3(:)   !delivered after HRU ran -> tomorrow
      real,    allocatable, public :: pw_eff(:)        !application efficiency kept across days
      real,    allocatable, public :: pw_surq(:)       !fraction to surface runoff kept across days
      integer, allocatable :: pw_fire_day(:)           !yyyyddd an irrigate action last fired (served HRU)
      real,    allocatable :: pw_fire_m3(:)            !demand of that action (m3)

      !! ---- per-POU daily totals (dimension = db_mx%wallo_pou)
      real,    allocatable, public :: pw_pou_dmd(:)
      real,    allocatable, public :: pw_pou_deliv(:)
      logical, allocatable, public :: pw_pou_delivered(:)  !deliver once per day
      logical, allocatable, public :: pw_pod_done(:)       !storage POD served at start of day (H9)

      integer, parameter, public :: pw_unit = 3333     !paddy_wallo_day.txt

      !! decision-table counter slots (pcom(j)%dtbl) for tables run by the bridge.
      !! conditions/actions take the slot position (iauto), not the lum.dtl number.
      integer, parameter :: pw_nslot = 4
      integer, allocatable :: pw_slot_db(:,:)     !lum.dtl number held in bridge slot k of HRU j
      integer, allocatable :: pw_slot_pos(:,:)    !position in pcom(j)%dtbl
      integer, allocatable :: pw_slot_day(:,:)    !yyyyddd the slot was last updated

      public :: paddy_wallo_init, paddy_wallo_start_of_day, paddy_wallo_pou_demand
      public :: paddy_wallo_distribute, paddy_wallo_hru_done, paddy_wallo_write_day
      public :: pw_paddy_demand_m3, pw_share, pw_to_mm
      public :: pw_hru_demand_m3, paddy_wallo_serve_hru, pw_res_demand_add
      public :: pw_fired_today, pw_mark_fired
      logical :: pw_out_open = .false.   !paddy_wallo_day.txt already open

      contains

!! ---------------------------------------------------------------------
!! H0  main.f90.in, after call water_allocation_read
!! ---------------------------------------------------------------------
      subroutine paddy_wallo_init
        use hydrograph_module,       only : sp_ob
        use maximum_data_module,     only : db_mx
        use water_allocation_module, only : pou
        use hru_module,              only : hru
        use reservoir_data_module,   only : wet_dat_c
        integer :: ipou, k, j, ires, nhru
        nhru = sp_ob%hru
        allocate (pw_served(nhru), pw_is_paddy(nhru), pw_done(nhru), pw_pou_of_hru(nhru))
        allocate (pw_dmd_m3(nhru), pw_deliv_m3(nhru), pw_carry_m3(nhru))
        allocate (pw_eff(nhru), pw_surq(nhru), pw_fire_day(nhru), pw_fire_m3(nhru))
        pw_fire_day = 0;  pw_fire_m3 = 0.
        pw_served = .false.;  pw_is_paddy = .false.;  pw_done = .false.
        pw_pou_of_hru = 0;    pw_dmd_m3 = 0.;  pw_deliv_m3 = 0.;  pw_carry_m3 = 0.
        pw_eff = 1.;          pw_surq = 0.

        do j = 1, nhru
          ires = hru(j)%dbs%surf_stor
          if (ires > 0) pw_is_paddy(j) = (wet_dat_c(ires)%hyd == 'paddy')
        end do

        if (db_mx%wallo_pou <= 0) return
        allocate (pw_pou_dmd(db_mx%wallo_pou), pw_pou_deliv(db_mx%wallo_pou))
        allocate (pw_pou_delivered(db_mx%wallo_pou))
        pw_pou_dmd = 0.;  pw_pou_deliv = 0.;  pw_pou_delivered = .false.
        allocate (pw_pod_done(max(1, db_mx%wallo_pod)))
        pw_pod_done = .false.

        do ipou = 1, db_mx%wallo_pou
          if (pou(ipou)%typ /= "irr") cycle
          do k = 1, pou(ipou)%irr%hru_num
            j = pou(ipou)%irr%hru(k)
            if (j < 1 .or. j > nhru) then
              write (9001,*) "paddy_wallo: POU", ipou, " lists HRU", j, " outside 1..", nhru
              cycle
            end if
            if (pw_served(j)) then
              write (9001,*) "paddy_wallo: HRU", j, " in two POUs; keeping POU", pw_pou_of_hru(j)
              cycle
            end if
            pw_served(j) = .true.
            pw_pou_of_hru(j) = ipou
          end do
        end do
        pw_on = any(pw_served)
        if (pw_on) then
          pw_out_open = .true.
          open (pw_unit, file="paddy_wallo_day.txt", recl=800)
          write (pw_unit,'(a)') "  jday   mon   day    yr   hru  pou paddy" //               &
            "      demand_m3       deliv_m3       carry_m3     applied_mm      runoff_mm" //      &
            "       depth_mm"
        end if
      end subroutine paddy_wallo_init

!! ---------------------------------------------------------------------
!! H1  time_control.f90 -- replaces the four irrig(:) = 0 lines
!! ---------------------------------------------------------------------
      subroutine paddy_wallo_start_of_day
        use hydrograph_module, only : irrig, hz
        use hru_module,        only : hru
        integer :: j, n
        real :: a, r
        !! irrig is allocated irrig(0:imax): loop over HRUs 1..n only (was 1..size(irrig),
        !! one past the end -> out-of-bounds stop on day 1)
        n = ubound(irrig, 1)
        if (allocated(pw_eff)) n = min(n, size(pw_eff))
        !! keep eff/surq set by irrp or irr.ops: remember them before zeroing
        if (allocated(pw_eff)) then
          do j = 1, n
            if (irrig(j)%eff > 0.) pw_eff(j) = irrig(j)%eff
            pw_surq(j) = irrig(j)%frac_surq
          end do
        end if
        irrig(:)%runoff  = 0.
        irrig(:)%applied = 0.
        irrig(:)%demand  = 0.
        do j = lbound(irrig, 1), ubound(irrig, 1)
          irrig(j)%water = hz              !distribute adds to it
        end do
        !! irrig(:)%eff is NOT zeroed any more (root cause 6)
        if (allocated(pw_pod_done)) pw_pod_done = .false.   !needed even with no irr POU
        if (allocated(pw_pou_delivered)) pw_pou_delivered = .false.
        if (.not. pw_on) return
        pw_done = .false.
        pw_dmd_m3 = 0.
        pw_deliv_m3 = 0.
        if (allocated(pw_pou_dmd)) pw_pou_dmd = 0.
        if (allocated(pw_pou_deliv)) pw_pou_deliv = 0.
        do j = 1, n
          if (pw_carry_m3(j) > 0.) then
            call pw_to_mm (pw_carry_m3(j), hru(j)%area_ha, pw_eff(j), pw_surq(j), a, r)
            irrig(j)%applied = a
            irrig(j)%runoff  = r
            pw_carry_m3(j) = 0.
          end if
        end do
      end subroutine paddy_wallo_start_of_day

!! ---------------------------------------------------------------------
!! H2  wallo_start_day.f90 -- demand of all HRUs in one irr POU (m3/day)
!! ---------------------------------------------------------------------
      real function paddy_wallo_pou_demand (ipou)
        use water_allocation_module, only : pou
        integer, intent(in) :: ipou
        integer :: k, j
        paddy_wallo_pou_demand = 0.
        do k = 1, pou(ipou)%irr%hru_num
          j = pou(ipou)%irr%hru(k)
          if (pw_pou_of_hru(j) /= ipou) cycle
          paddy_wallo_pou_demand = paddy_wallo_pou_demand + pw_hru_demand_m3 (j, pou(ipou)%irr%dtbl_num(k))
        end do
        pw_pou_dmd(ipou) = paddy_wallo_pou_demand
      end function paddy_wallo_pou_demand

!! ---------------------------------------------------------------------
!! demand of ONE served HRU for today (m3) -- used by both water allocation
!! designs: 62.0.1 POU/POD (above) and the legacy 61.0.1 objects (wallo61_module)
!!   id_dtbl > 0 : run that lum decision table first (H4 makes it demand-only)
!!   paddy       : ponding deficit, hmax - depth when depth < hmin
!!   upland      : irrig(j)%demand set by the decision table (irr_demand action)
!! ---------------------------------------------------------------------
      real function pw_hru_demand_m3 (j, id_dtbl)
        use hydrograph_module,       only : irrig, ob
        use hru_module,              only : hru, ihru
        use reservoir_module,        only : wet_ob
        use reservoir_data_module,   only : wet_dat_c
        use conditional_module,      only : d_tbl, dtbl_lum
        use climate_module,          only : wst
        integer, intent(in) :: j, id_dtbl
        integer :: iob, ires, id, iauto
        real :: pcp
        external :: conditions, actions
        ihru = j                         !actions/wet routines read ihru
        irrig(j)%demand = 0.
        !! paddy status can change during the run (impound_on / impound_off actions
        !! set hru%dbs%surf_stor), so refresh it every day
        ires = hru(j)%dbs%surf_stor
        pw_is_paddy(j) = .false.
        if (ires > 0) pw_is_paddy(j) = (wet_dat_c(ires)%hyd == 'paddy')
        !! decision table may fire an irrigate action (pw_mark_fired) or set a demand
        !! (irr_demand / irr_wallo). conditions/actions take the HRU's counter-slot
        !! position, not the lum.dtl number (passing the number gave "index above upper
        !! bound" of pcom%dtbl)
        id = id_dtbl
        if (id > 0) then
          iauto = pw_dtbl_slot (j, id)
          d_tbl => dtbl_lum(id)
          iob = j
          call conditions (j, iauto)
          call actions (j, iob, iauto)    !H4: demand only, no withdrawal
        end if
        if (pw_fired_today(j)) then
          !! irrigate action (native amount: ponding hmax - depth, or const mm)
          pw_dmd_m3(j) = pw_fire_m3(j)
          if (pw_dmd_gross) pw_dmd_m3(j) = pw_dmd_m3(j) / max(pw_eff(j) * (1. - pw_surq(j)), 0.01)
        else if (pw_is_paddy(j) .and. hru(j)%paddy_irr > 0) then
          !! manual paddy irrigation (irrp), same rule as native wet_irrp: when depth < hmin,
          !! hmax - depth - today's rain (weather is generated before the start of day)
          pw_dmd_m3(j) = pw_paddy_demand_m3 (wet_ob(j)%depth * 1000., hru(j)%irr_hmin,     &
                           hru(j)%irr_hmax, hru(j)%area_ha, pw_eff(j), pw_surq(j), .false.)
          if (pw_dmd_m3(j) > 0.) then
            pcp = wst(ob(hru(j)%obj_no)%wst)%weat%precip
            pw_dmd_m3(j) = max(0., pw_dmd_m3(j) - pcp * hru(j)%area_ha * 10.)
            if (pw_dmd_gross) pw_dmd_m3(j) = pw_dmd_m3(j) / max(pw_eff(j) * (1. - pw_surq(j)), 0.01)
          end if
        else
          !! irr_demand / irr_wallo actions
          pw_dmd_m3(j) = max(0., irrig(j)%demand)
        end if
        irrig(j)%demand = pw_dmd_m3(j)    !keep it visible for conditions and output
        pw_hru_demand_m3 = pw_dmd_m3(j)
      end function pw_hru_demand_m3

!! ---------------------------------------------------------------------
!! served HRU: an irrigate action fired today (once per day; see actions.f90 H4)
!! ---------------------------------------------------------------------
      logical function pw_fired_today (j)
        use time_module, only : time
        integer, intent(in) :: j
        pw_fired_today = .false.
        if (.not. allocated(pw_fire_day)) return
        if (j < 1 .or. j > size(pw_fire_day)) return
        pw_fired_today = (pw_fire_day(j) == time%yrc * 1000 + time%day)
      end function pw_fired_today

      subroutine pw_mark_fired (j, dmd_m3, eff, surq)
        use time_module,       only : time
        use hydrograph_module, only : irrig
        integer, intent(in) :: j
        real, intent(in) :: dmd_m3, eff, surq     !eff/surq < 0: keep the current ones
        if (.not. allocated(pw_fire_day)) return
        if (j < 1 .or. j > size(pw_fire_day)) return
        pw_fire_day(j) = time%yrc * 1000 + time%day
        pw_fire_m3(j) = max(0., dmd_m3)
        if (eff > 0.) then                        !irr.ops of the action, as the native branch
          pw_eff(j) = eff
          pw_surq(j) = max(0., surq)
          irrig(j)%eff = eff
          irrig(j)%frac_surq = pw_surq(j)
        end if
      end subroutine pw_mark_fired

!! ---------------------------------------------------------------------
!! counter slot of lum.dtl table id for HRU j:
!!   * the table is one of the HRU's automatic operations -> that position (iauto)
!!   * otherwise (table named only in the water allocation file) -> an extra slot
!!     appended to pcom(j)%dtbl once, kept up to date here as hru_control does for
!!     scheduled tables (days_act advances daily, num_actions resets each year)
!! ---------------------------------------------------------------------
      integer function pw_dtbl_slot (j, id)
        use hru_module,            only : hru
        use plant_module,          only : pcom, auto_operations
        use mgt_operations_module, only : sched
        use conditional_module,    only : dtbl_lum
        use time_module,           only : time
        integer, intent(in) :: j, id
        integer :: isched, iauto, k, n, stamp, nact
        type (auto_operations), dimension(:), allocatable :: tmp

        !! 1 scheduled automatic operation
        isched = hru(j)%mgt_ops
        if (isched > 0) then
          do iauto = 1, sched(isched)%num_autos
            if (sched(isched)%num_db(iauto) == id) then
              pw_dtbl_slot = iauto
              return
            end if
          end do
        end if

        if (.not. allocated(pw_slot_db)) then
          allocate (pw_slot_db(size(pw_served), pw_nslot), pw_slot_pos(size(pw_served), pw_nslot))
          allocate (pw_slot_day(size(pw_served), pw_nslot))
          pw_slot_db = 0;  pw_slot_pos = 0;  pw_slot_day = 0
        end if
        nact = dtbl_lum(id)%acts
        stamp = time%yrc * 1000 + time%day

        !! 2 extra slot already made for this table
        do k = 1, pw_nslot
          if (pw_slot_db(j,k) == id) then
            pw_dtbl_slot = pw_slot_pos(j,k)
            if (pw_slot_day(j,k) /= stamp) then
              !! new day: advance days since action; new year: reset yearly counts
              where (pcom(j)%dtbl(pw_dtbl_slot)%days_act > 0)                         &
                pcom(j)%dtbl(pw_dtbl_slot)%days_act = pcom(j)%dtbl(pw_dtbl_slot)%days_act + 1
              if (pw_slot_day(j,k) / 1000 /= time%yrc) pcom(j)%dtbl(pw_dtbl_slot)%num_actions = 1
              pw_slot_day(j,k) = stamp
            end if
            return
          end if
        end do

        !! 3 make a new slot at the end of pcom(j)%dtbl
        k = 0
        do iauto = 1, pw_nslot
          if (pw_slot_db(j,iauto) == 0) then
            k = iauto
            exit
          end if
        end do
        if (k == 0) then
          write (9001,*) "paddy_wallo: HRU", j, " uses more than", pw_nslot, " bridge decision tables"
          k = pw_nslot
        end if
        n = 0
        if (allocated(pcom(j)%dtbl)) n = size(pcom(j)%dtbl)
        allocate (tmp(n + 1))
        if (n > 0) tmp(1:n) = pcom(j)%dtbl
        allocate (tmp(n + 1)%num_actions(nact), tmp(n + 1)%days_act(nact))
        tmp(n + 1)%num_actions = 1
        tmp(n + 1)%days_act = 0
        call move_alloc (tmp, pcom(j)%dtbl)
        pw_slot_db(j,k) = id
        pw_slot_pos(j,k) = n + 1
        pw_slot_day(j,k) = stamp
        pw_dtbl_slot = n + 1
      end function pw_dtbl_slot

!! ---------------------------------------------------------------------
!! RESERVOIR DEMAND RECORD: add irrigation demand (m3) of an HRU downstream of a
!! reservoir to that reservoir's daily record (called by the res_irr_dmd action).
!! res_control keeps it in the monthly demand memory (d_mon_past) that the
!! irrigation-reservoir release rule "irr-h06" (Hanasaki et al. 2006) uses. The
!! demand is only recorded, not withdrawn: the reservoir RELEASES water to the river
!! and the irrigators take it there (Teran et al., GMD 2026). Do not call this for
!! water withdrawn directly from reservoir storage, or it is counted twice.
!! The first call of a day starts a new record; later calls that day add to it
!! (res_irr_dmd used to keep only the last HRU processed).
!! ---------------------------------------------------------------------
      subroutine pw_res_demand_add (jres, dmd_m3)
        use reservoir_module, only : res_ob
        use time_module,      only : time
        integer, intent(in) :: jres
        real, intent(in) :: dmd_m3
        integer :: stamp
        if (.not. allocated(res_ob)) return
        if (jres < 1 .or. jres > ubound(res_ob, 1)) return
        stamp = time%yrc * 1000 + time%day
        if (res_ob(jres)%irrig_day /= stamp) then
          res_ob(jres)%irrig_day = stamp
          res_ob(jres)%d_irrig_day = 0.
          res_ob(jres)%irrig_track = res_ob(jres)%irrig_track + 1
        end if
        res_ob(jres)%d_irrig_day = res_ob(jres)%d_irrig_day + max(0., dmd_m3)
      end subroutine pw_res_demand_add

!! ---------------------------------------------------------------------
!! mark an HRU as served by water allocation (legacy 61.0.1 objects)
!! ---------------------------------------------------------------------
      subroutine paddy_wallo_serve_hru (j)
        integer, intent(in) :: j
        if (.not. allocated(pw_served)) return
        if (j < 1 .or. j > size(pw_served)) return
        pw_served(j) = .true.
        if (.not. pw_on) then
          pw_on = .true.
          if (.not. pw_out_open) then
            open (pw_unit, file="paddy_wallo_day.txt", recl=800)
            write (pw_unit,'(a)') "  jday   mon   day    yr   hru  pou paddy" //               &
              "      demand_m3       deliv_m3       carry_m3     applied_mm      runoff_mm" //      &
              "       depth_mm"
            pw_out_open = .true.
          end if
        end if
      end subroutine paddy_wallo_serve_hru

!! ---------------------------------------------------------------------
!! H5  wallo_pou_deliv.f90 case ("irr") -- share delivered water
!! ---------------------------------------------------------------------
      subroutine paddy_wallo_distribute (ipou)
        use water_allocation_module, only : pou
        use hydrograph_module,       only : irrig, poud_om, operator(+), operator(*)
        use hru_module,              only : hru
        use plant_module,            only : pcom
        integer, intent(in) :: ipou
        integer :: n, k, j
        real    :: avail, rto, a, r
        real,    allocatable :: dmd(:), out(:)
        logical, allocatable :: isp(:)
        integer, allocatable :: idx(:)

        !! once-per-day delivery is enforced in wallo_control (H6a)
        n = pou(ipou)%irr%hru_num
        if (n <= 0) return
        allocate (dmd(n), out(n), isp(n), idx(n))
        do k = 1, n
          j = pou(ipou)%irr%hru(k)
          idx(k) = j
          dmd(k) = 0.
          isp(k) = .false.
          if (pw_pou_of_hru(j) == ipou) then
            dmd(k) = pw_dmd_m3(j)
            isp(k) = pw_is_paddy(j)
          end if
        end do

        avail = poud_om(ipou)%pods%flo
        call pw_share (n, avail, dmd, isp, pw_paddy_first, out)

        do k = 1, n
          j = idx(k)
          if (out(k) <= 0.) cycle
          pw_deliv_m3(j) = pw_deliv_m3(j) + out(k)
          pw_pou_deliv(ipou) = pw_pou_deliv(ipou) + out(k)
          !! organics/minerals travel with the water in proportion
          rto = 0.
          if (avail > 1.e-9) rto = out(k) / avail
          irrig(j)%water = irrig(j)%water + rto * poud_om(ipou)%pods
          if (pw_done(j)) then
            pw_carry_m3(j) = pw_carry_m3(j) + out(k)  !HRU already ran today
          else
            call pw_to_mm (out(k), hru(j)%area_ha, pw_eff(j), pw_surq(j), a, r)
            irrig(j)%applied = irrig(j)%applied + a
            irrig(j)%runoff  = irrig(j)%runoff + r
            hru(j)%irr_yr    = hru(j)%irr_yr + a
          end if
          pcom(j)%days_irr = 1
        end do
        !! surplus = avail - sum(out) is returned to PORs by wallo_return
        deallocate (dmd, out, isp, idx)
      end subroutine paddy_wallo_distribute

!! ---------------------------------------------------------------------
!! H3  end of hru_control.f90
!! ---------------------------------------------------------------------
      subroutine paddy_wallo_hru_done (j)
        integer, intent(in) :: j
        if (pw_on) pw_done(j) = .true.
      end subroutine paddy_wallo_hru_done

!! ---------------------------------------------------------------------
!! H10 command.f90 after the object loop
!! ---------------------------------------------------------------------
      subroutine paddy_wallo_write_day
        use time_module,       only : time
        use hydrograph_module, only : irrig
        use reservoir_module,  only : wet_ob
        integer :: j
        character(len=1) :: p
        if (.not. pw_on) return
        do j = 1, size(pw_served)
          if (.not. pw_served(j)) cycle
          p = 'n'
          if (pw_is_paddy(j)) p = 'y'
          write (pw_unit,'(4i6,i6,i5,a6,6f15.3)') time%day, time%mo, time%day_mo, time%yrc,   &
            j, pw_pou_of_hru(j), p, pw_dmd_m3(j), pw_deliv_m3(j), pw_carry_m3(j),             &
            irrig(j)%applied, irrig(j)%runoff, wet_ob(j)%depth * 1000.
        end do
      end subroutine paddy_wallo_write_day

      end module paddy_wallo_module
