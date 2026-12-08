!! Copyright (C) 2026 Eliana (The University of Sydney)
!! License: GNU LGPL version 2.1, the same as SWAT+ (see LICENSE in the repository root).
!! Part of a modified version of SWAT+ (https://github.com/swat-model/swatplus).
!! Contains code adapted from SWAT+ tag 62.0.0 (commit de210d6) by the SWAT+ developers.
!! =====================================================================
!! wallo620_module.f90 -- the water allocation of SWAT+ rev. 62.0.0 (tag 62.0.0,
!! commit de210d6, 15 Jun 2026) ported into rev. 62.0.1 and connected to rice
!! paddies. Version 0.12.
!!
!! Why: in 62.0.1 the new POU/POD water allocation is "undergoing a major
!! overhaul" and does not work; the 62.0.0 design (transfer objects in
!! water_allocation.wro) did. This module runs that design inside 62.0.1.
!!
!! Switch (main.f90.in): if the file.cio "water_rights" line names a file whose
!! name contains "water_allocation" (e.g. water_allocation.wro), it is read here in
!! the 62.0.0 format and the 62.0.1 POU/POD reader is skipped.
!!
!! All names carry a w620_ prefix so nothing collides with the 62.0.1
!! water_allocation_module, which other 62.0.1 code still uses.
!!
!! Transfer objects (one line each, processed in file order every day):
!!   trn_typ  ave_day  : amount m3/s every day
!!            div_min  : channel flow minus amount (m3/s)        (channel source)
!!            div_frac : fraction 'amount' of channel flow       (channel source)
!!            outflo   : all outflow of the single source (osrc, osrc_a, cha)
!!            dtbl_con : flow-control decision table (action wallo_dmd -> dmd_m3)
!!            dtbl_lum : HRU irrigation decision table, receiver hru
!!   sources  cha, res, aqu (incl. gwflow pumping), unl, osrc (recall), osrc_a (exco)
!!   receiver hru, cha, res, aqu
!! Sequencing as in 62.0.0: transfers without a channel source run at the start
!! of the day; a transfer whose source is a channel runs when that channel is
!! routed (sd_channel_control3) and the following non-channel transfers run right
!! after it.
!!
!! Paddy connection (receiver hru, trn_typ dtbl_lum):
!!   * paddy HRU  -> demand = ponding deficit (hmax - depth when depth < hmin),
!!                   hmin/hmax from irrp or a ponding action (irr_wallo, irrigate)
!!   * upland HRU -> demand = irrig(j)%demand from its decision table (62.0.0 rule)
!!   * water goes to irrig(j)%applied (pond via wetland_control, soil via
!!     swr_percmain); water arriving after the HRU ran is carried to tomorrow
!!   * served HRUs never withdraw water themselves (hooks H3/H4/H7)
!!
!! Changes to 62.0.0 behaviour ("620 fix" in the code):
!!   1 partial withdrawal from res and aqu (switch w620_partial); cha and osrc
!!     were already partial in 62.0.0
!!   2 aquifer: outflow fraction computed before storage is reduced; optional
!!     max depth to water table (wdraw_lim > 0, m) as in the source comments
!!   3 hru runoff used 'amount' instead of the water delivered
!!   4 unmet no longer subtracts earlier withdrawals twice
!!   5 dtbl_lum / dtbl_con cross-walk stored on trn(i) (was trn(itrn))
!!   6 channel transfer added to ob%trans instead of overwriting it
!!   7 trn_cur = 0 no longer indexes trn(0) in the channel loop
!! Not ported (warning in diagnostics.out): sources wtp, use, stor, can; receivers
!! wtp, use, stor, can, orcv; salt / constituent irrigation accounting.
!! =====================================================================
      module wallo620_module

      use hydrograph_module, only : hyd_output, operator(+), operator(*)
      implicit none
      private

      logical, public :: w620_on = .false.        !62.0.0 water allocation active
      logical, public :: w620_partial = .true.    !620 fix 1

      type w620_source
        character (len=10) :: typ = ""            !cha, res, aqu, unl, osrc, osrc_a
        integer :: num = 0
        character (len=10) :: conv_typ = ""
        integer :: conv_num = 0
        character (len=25) :: dtbl_lim = ""
        real :: wdraw_lim = 0.                    !res: frac of pvol; cha: min flow m3/s; aqu: max depth m (0 = none)
        real :: frac = 0.
        character (len=1) :: comp = "n"
      end type w620_source

      type w620_receiver
        character (len=10) :: typ = ""            !hru, cha, res, aqu
        integer :: num = 0
        integer :: frac = 0
      end type w620_receiver

      type w620_transfer
        integer :: num = 0
        character (len=10) :: trn_typ = ""
        character (len=40) :: trn_typ_name = ""
        real :: amount = 0.
        character (len=2) :: right = ""
        integer :: src_num = 0
        character (len=25) :: dtbl_src = ""
        type (w620_source), dimension(:), allocatable :: src
        type (w620_receiver) :: rcv
        integer :: ch_src = 0                     !channel number if a source is a channel
        integer :: dtbl_num = 0                   !dtbl_flo number (dtbl_con)
        integer :: dtbl_lum = 0                   !dtbl_lum number (dtbl_lum)
        real :: irr_eff = 0.
        real :: surq = 0.
        integer, dimension(:), allocatable :: osrc_rec    !recall number per source (osrc)
        integer, dimension(:), allocatable :: osrc_aa     !exco number per source (osrc_a)
        !! today
        real :: trn_flo = 0.                      !m3 demand
        real :: unmet_m3 = 0.
        real :: withdr_tot = 0.
        real, dimension(:), allocatable :: s_dmd, s_wdr, s_unm
        type (hyd_output) :: h_tot
      end type w620_transfer

      type w620_object
        character (len=25) :: name = ""
        character (len=25) :: rule_typ = ""
        integer :: trn_obs = 0
        integer :: trn_cur = 1
        type (w620_transfer), dimension(:), allocatable :: trn
      end type w620_object

      type (w620_object), dimension(:), allocatable, public :: w620

      real :: trn_m3 = 0.                          !channel flow (m3) when called from a channel
      integer, parameter :: w620_unit = 3338       !wallo620_day.txt
      logical :: out_open = .false.
      logical :: warned_typ = .false., warned_salt = .false.

      public :: w620_detect, w620_read, w620_link_bridge, w620_start_day, w620_channel, w620_write_day

      contains

!! ---------------------------------------------------------------------
      subroutine w620_detect
        use input_file_module, only : in_wallo
        character (len=25) :: nm
        integer :: i
        logical :: ex
        nm = in_wallo%pou
        do i = 1, len_trim(nm)
          if (nm(i:i) >= 'A' .and. nm(i:i) <= 'Z') nm(i:i) = achar(iachar(nm(i:i)) + 32)
        end do
        w620_on = .false.
        if (index(nm, "water_allocation") > 0) then
          inquire (file=in_wallo%pou, exist=ex)
          w620_on = ex
          if (.not. ex) write (9001,*) "water allocation: ", trim(in_wallo%pou), " named in file.cio not found"
        end if
      end subroutine w620_detect

!! ---------------------------------------------------------------------
!! read water_allocation.wro (62.0.0 format)
!! ---------------------------------------------------------------------
      subroutine w620_read
        use input_file_module,     only : in_wallo
        use maximum_data_module,   only : db_mx
        use conditional_module,    only : dtbl_lum, dtbl_flo
        use mgt_operations_module, only : irrop_db
        use recall_module,         only : recall_db
        use exco_module,           only : exco_db, exco_om_name
        character (len=80) :: titldum, header
        integer :: eof, imax, iwro, itrn, i, k, n, is, idb, idb_irr, ie

        eof = 0
        open (107, file=in_wallo%pou)
        read (107,*,iostat=eof) titldum
        if (eof /= 0) goto 900
        read (107,*,iostat=eof) imax
        if (eof /= 0 .or. imax <= 0) goto 900
        allocate (w620(imax))

        do iwro = 1, imax
          read (107,*,iostat=eof) header
          read (107,*,iostat=eof) w620(iwro)%name, w620(iwro)%rule_typ, w620(iwro)%trn_obs
          if (eof /= 0) goto 900
          read (107,*,iostat=eof) header
          allocate (w620(iwro)%trn(w620(iwro)%trn_obs))

          do itrn = 1, w620(iwro)%trn_obs
            read (107,*,iostat=eof) i
            if (eof /= 0) goto 900
            if (i < 1 .or. i > w620(iwro)%trn_obs) i = itrn
            backspace (107)
            read (107,*,iostat=eof) k, w620(iwro)%trn(i)%trn_typ, w620(iwro)%trn(i)%trn_typ_name,          &
                    w620(iwro)%trn(i)%amount, w620(iwro)%trn(i)%right, n
            w620(iwro)%trn(i)%num = i
            w620(iwro)%trn(i)%src_num = n
            allocate (w620(iwro)%trn(i)%src(n), w620(iwro)%trn(i)%osrc_rec(n), w620(iwro)%trn(i)%osrc_aa(n))
            allocate (w620(iwro)%trn(i)%s_dmd(n), w620(iwro)%trn(i)%s_wdr(n), w620(iwro)%trn(i)%s_unm(n))
            w620(iwro)%trn(i)%osrc_rec = 0;  w620(iwro)%trn(i)%osrc_aa = 0
            w620(iwro)%trn(i)%s_dmd = 0.;  w620(iwro)%trn(i)%s_wdr = 0.;  w620(iwro)%trn(i)%s_unm = 0.
            backspace (107)
            read (107,*,iostat=eof) k, w620(iwro)%trn(i)%trn_typ, w620(iwro)%trn(i)%trn_typ_name,          &
              w620(iwro)%trn(i)%amount, w620(iwro)%trn(i)%right, n, w620(iwro)%trn(i)%dtbl_src,             &
              (w620(iwro)%trn(i)%src(is), is = 1, n), w620(iwro)%trn(i)%rcv
            if (eof /= 0) goto 900

            !! HRU irrigation decision table and its irr.ops efficiency (620 fix 5: trn(i))
            if (w620(iwro)%trn(i)%trn_typ == "dtbl_lum") then
              do idb = 1, db_mx%dtbl_lum
                if (w620(iwro)%trn(i)%trn_typ_name == dtbl_lum(idb)%name) then
                  w620(iwro)%trn(i)%dtbl_lum = idb
                  do idb_irr = 1, db_mx%irrop_db
                    if (dtbl_lum(idb)%act(1)%option == irrop_db(idb_irr)%name) then
                      w620(iwro)%trn(i)%irr_eff = irrop_db(idb_irr)%eff
                      w620(iwro)%trn(i)%surq = irrop_db(idb_irr)%surq
                      exit
                    end if
                  end do
                  exit
                end if
              end do
              if (w620(iwro)%trn(i)%dtbl_lum == 0) write (9001,*) "water_allocation.wro: lum decision table ",   &
                                                    trim(w620(iwro)%trn(i)%trn_typ_name), " not found"
            end if
            !! flow-control decision table
            if (w620(iwro)%trn(i)%trn_typ == "dtbl_con") then
              do idb = 1, db_mx%dtbl_flo
                if (w620(iwro)%trn(i)%trn_typ_name == dtbl_flo(idb)%name) then
                  w620(iwro)%trn(i)%dtbl_num = idb
                  exit
                end if
              end do
            end if
            !! sources: channel, outside sources, unsupported types
            do is = 1, n
              select case (w620(iwro)%trn(i)%src(is)%typ)
              case ("cha")
                if (w620(iwro)%trn(i)%ch_src == 0) w620(iwro)%trn(i)%ch_src = w620(iwro)%trn(i)%src(is)%num
              case ("osrc")
                k = w620(iwro)%trn(i)%src(is)%num
                if (allocated(recall_db)) then
                  if (k >= 1 .and. k <= ubound(recall_db, 1)) w620(iwro)%trn(i)%osrc_rec(is) = recall_db(k)%iorg_min
                end if
              case ("osrc_a")
                ie = w620(iwro)%trn(i)%src(is)%num
                if (allocated(exco_db)) then
                  if (ie >= 1 .and. ie <= ubound(exco_db, 1)) then
                    do k = 1, db_mx%exco_om
                      if (exco_db(ie)%om_file == exco_om_name(k)) then
                        w620(iwro)%trn(i)%osrc_aa(is) = k
                        exit
                      end if
                    end do
                  end if
                end if
              case ("res", "aqu", "unl")
              case default
                call warn_typ ("source", w620(iwro)%trn(i)%src(is)%typ)
              end select
            end do
            select case (w620(iwro)%trn(i)%rcv%typ)
            case ("hru", "cha", "res", "aqu")
            case default
              call warn_typ ("receiver", w620(iwro)%trn(i)%rcv%typ)
            end select
          end do
        end do
        close (107)
        write (9001,*) "water allocation: 62.0.0 format read from ", trim(in_wallo%pou), ",", imax, " objects"
        return

900     close (107)
        write (9001,*) "water allocation: error reading ", trim(in_wallo%pou), " (62.0.0 format)"
        if (.not. allocated(w620)) allocate (w620(0))
        w620_on = .false.
      end subroutine w620_read

      subroutine warn_typ (what, typ)
        character (len=*), intent(in) :: what, typ
        write (9001,*) "water allocation 62.0.0: ", what, " type ", trim(typ), " not ported to 62.0.1; ignored"
        warned_typ = .true.
      end subroutine warn_typ

!! ---------------------------------------------------------------------
!! after paddy_wallo_init: mark HRU receivers as served
!! ---------------------------------------------------------------------
      subroutine w620_link_bridge
        use paddy_wallo_module,      only : paddy_wallo_serve_hru
        use constituent_mass_module, only : cs_db
        integer :: iw, it
        do iw = 1, size(w620)
          do it = 1, w620(iw)%trn_obs
            if (w620(iw)%trn(it)%rcv%typ == "hru") call paddy_wallo_serve_hru (w620(iw)%trn(it)%rcv%num)
          end do
        end do
        if ((cs_db%num_salts > 0 .or. cs_db%num_cs > 0) .and. .not. warned_salt) then
          write (9001,*) "water allocation 62.0.0: salt/constituent irrigation accounting not ported"
          warned_salt = .true.
        end if
      end subroutine w620_link_bridge

!! ---------------------------------------------------------------------
!! start of day: reset the sequence and run transfers up to the first one
!! that has a channel source
!! ---------------------------------------------------------------------
      subroutine w620_start_day
        integer :: iw, it
        if (.not. w620_on) return
        do iw = 1, size(w620)
          !! zero today's values so a transfer not reached today does not show yesterday's
          do it = 1, w620(iw)%trn_obs
            w620(iw)%trn(it)%trn_flo = 0.
            w620(iw)%trn(it)%withdr_tot = 0.
            w620(iw)%trn(it)%unmet_m3 = 0.
            w620(iw)%trn(it)%s_dmd = 0.
            w620(iw)%trn(it)%s_wdr = 0.
            w620(iw)%trn(it)%s_unm = 0.
          end do
          w620(iw)%trn_cur = 1
          call run_ready (iw)
        end do
      end subroutine w620_start_day

      subroutine run_ready (iw)
        integer, intent(in) :: iw
        do while (w620(iw)%trn_cur >= 1 .and. w620(iw)%trn_cur <= w620(iw)%trn_obs)
          if (w620(iw)%trn(w620(iw)%trn_cur)%ch_src > 0) exit
          call w620_control (iw)
        end do
      end subroutine run_ready

!! ---------------------------------------------------------------------
!! sd_channel_control3: transfers whose source is this channel (ht2 = flow)
!! ---------------------------------------------------------------------
      subroutine w620_channel (ich)
        use hydrograph_module, only : ht2
        integer, intent(in) :: ich
        integer :: iw
        if (.not. w620_on) return
        do iw = 1, size(w620)
          do while (w620(iw)%trn_cur >= 1 .and. w620(iw)%trn_cur <= w620(iw)%trn_obs)   !620 fix 7
            if (w620(iw)%trn(w620(iw)%trn_cur)%ch_src /= ich) exit
            trn_m3 = ht2%flo
            call w620_control (iw)
          end do
          call run_ready (iw)
        end do
      end subroutine w620_channel

!! ---------------------------------------------------------------------
!! one transfer (62.0.0 wallo_control), then advance the sequence
!! ---------------------------------------------------------------------
      subroutine w620_control (iw)
        use hydrograph_module,  only : irrig, hz, ob, res
        use hru_module,         only : hru
        use plant_module,       only : pcom
        use sd_channel_module,  only : sd_ch
        use aquifer_module,     only : aqu_d, aqu_prm
        use paddy_wallo_module, only : pw_done, pw_carry_m3, pw_deliv_m3, pw_eff, pw_surq, pw_to_mm
        integer, intent(in) :: iw
        integer :: it, is, j, iob
        real :: eff, surq, a, r

        it = w620(iw)%trn_cur
        w620(iw)%trn(it)%s_dmd = 0.;  w620(iw)%trn(it)%s_wdr = 0.;  w620(iw)%trn(it)%s_unm = 0.
        w620(iw)%trn(it)%withdr_tot = 0.
        w620(iw)%trn(it)%h_tot = hz

        call w620_demand (iw, it)
        w620(iw)%trn(it)%unmet_m3 = w620(iw)%trn(it)%trn_flo
        do is = 1, w620(iw)%trn(it)%src_num
          w620(iw)%trn(it)%s_dmd(is) = w620(iw)%trn(it)%src(is)%frac * w620(iw)%trn(it)%trn_flo
          !! NOTE: a direct withdrawal from reservoir storage is NOT added to the reservoir's
          !! irrigation demand memory (irr-h06 release): that memory means "release this to
          !! the river for irrigators downstream". Adding it here would take the water twice.
          !! For irrigators downstream of a reservoir, use res_irr_dmd in their decision table.
        end do

        if (w620(iw)%trn(it)%trn_flo > 0.) then
          do is = 1, w620(iw)%trn(it)%src_num
            if (w620(iw)%trn(it)%s_dmd(is) > 1.e-6) call w620_withdraw (iw, it, is, w620(iw)%trn(it)%s_dmd(is))
          end do
          do is = 1, w620(iw)%trn(it)%src_num
            if (w620(iw)%trn(it)%src(is)%comp == "y" .and. w620(iw)%trn(it)%unmet_m3 > 1.e-6) then
              call w620_withdraw (iw, it, is, w620(iw)%trn(it)%unmet_m3)
            end if
          end do
          w620(iw)%trn(it)%withdr_tot = sum(w620(iw)%trn(it)%s_wdr)

          j = w620(iw)%trn(it)%rcv%num
          if (w620(iw)%trn(it)%withdr_tot > 0. .and. j > 0) then
            select case (w620(iw)%trn(it)%rcv%typ)
            case ("hru")
              eff = w620(iw)%trn(it)%irr_eff
              surq = w620(iw)%trn(it)%surq
              if (eff <= 0.) then
                eff = pw_eff(j)
                surq = pw_surq(j)
              end if
              pw_deliv_m3(j) = pw_deliv_m3(j) + w620(iw)%trn(it)%withdr_tot
              if (pw_done(j)) then
                pw_carry_m3(j) = pw_carry_m3(j) + w620(iw)%trn(it)%withdr_tot   !HRU already ran today
              else
                call pw_to_mm (w620(iw)%trn(it)%withdr_tot, hru(j)%area_ha, eff, surq, a, r)
                irrig(j)%applied = irrig(j)%applied + a
                irrig(j)%runoff  = irrig(j)%runoff + r        !620 fix 3: was amount * surq
                irrig(j)%water   = irrig(j)%water + w620(iw)%trn(it)%h_tot
                hru(j)%irr_yr    = hru(j)%irr_yr + a
              end if
              pcom(j)%days_irr = 1
            case ("cha")
              iob = sd_ch(j)%obj_no
              ob(iob)%trans = ob(iob)%trans + w620(iw)%trn(it)%h_tot      !620 fix 6: was '='
            case ("res")
              res(j) = res(j) + w620(iw)%trn(it)%h_tot
            case ("aqu")
              aqu_d(j)%stor = aqu_d(j)%stor + w620(iw)%trn(it)%h_tot%flo / (10. * aqu_prm(j)%area_ha)
              aqu_d(j)%no3_st = aqu_d(j)%no3_st + w620(iw)%trn(it)%h_tot%no3
              aqu_d(j)%minp = aqu_d(j)%minp + w620(iw)%trn(it)%h_tot%solp
            end select
          end if
        end if

        w620(iw)%trn_cur = w620(iw)%trn_cur + 1
        if (w620(iw)%trn_cur > w620(iw)%trn_obs) w620(iw)%trn_cur = 0
      end subroutine w620_control

!! ---------------------------------------------------------------------
!! demand of one transfer (62.0.0 wallo_demand + paddy)
!! ---------------------------------------------------------------------
      subroutine w620_demand (iw, it)
        use hydrograph_module,  only : recall, exco, icmd
        use conditional_module, only : d_tbl, dtbl_flo
        use time_module,        only : time
        use water_allocation_module, only : dmd_m3            !set by the wallo_dmd action
        use paddy_wallo_module, only : pw_hru_demand_m3
        integer, intent(in) :: iw, it
        integer :: irec, ie, id, j
        real :: d
        external :: conditions, actions

        d = 0.
        select case (w620(iw)%trn(it)%trn_typ)
        case ("outflo")
          select case (w620(iw)%trn(it)%src(1)%typ)
          case ("osrc")
            irec = w620(iw)%trn(it)%osrc_rec(1)
            if (irec > 0) d = recall_flo (irec)
          case ("osrc_a")
            ie = w620(iw)%trn(it)%osrc_aa(1)
            if (ie > 0) d = exco(ie)%flo
          case ("cha")
            d = trn_m3
          end select
        case ("ave_day")
          d = 86400. * w620(iw)%trn(it)%amount
        case ("div_min")
          d = max(0., trn_m3 - 86400. * w620(iw)%trn(it)%amount)
        case ("div_frac")
          d = trn_m3 * w620(iw)%trn(it)%amount
        case ("dtbl_con")
          id = w620(iw)%trn(it)%dtbl_num
          if (id > 0) then
            d_tbl => dtbl_flo(id)
            j = 0
            dmd_m3 = 0.
            call conditions (j, id)
            call actions (j, icmd, id)
            d = dmd_m3
          end if
        case ("dtbl_lum")
          if (w620(iw)%trn(it)%rcv%typ == "hru") then
            !! runs the HRU's decision table; paddy -> ponding deficit, upland -> irrig(j)%demand
            d = pw_hru_demand_m3 (w620(iw)%trn(it)%rcv%num, w620(iw)%trn(it)%dtbl_lum)
          end if
        end select
        w620(iw)%trn(it)%trn_flo = max(0., d)
      contains
        real function recall_flo (ir)
          integer, intent(in) :: ir
          recall_flo = 0.
          select case (recall(ir)%typ)
          case (1);  recall_flo = recall(ir)%hd(time%day,time%yrs)%flo
          case (2);  recall_flo = recall(ir)%hd(time%mo,time%yrs)%flo
          case (3);  recall_flo = recall(ir)%hd(1,time%yrs)%flo
          end select
        end function recall_flo
      end subroutine w620_demand

!! ---------------------------------------------------------------------
!! withdraw from one source (62.0.0 wallo_withdraw, with fixes)
!! ---------------------------------------------------------------------
      subroutine w620_withdraw (iw, it, is, want)
        use hydrograph_module, only : ht2, hz, res, recall, exco
        use reservoir_module,  only : res_ob
        use aquifer_module,    only : aqu_d, aqu_dat, aqu_prm
        use time_module,       only : time
        use basin_module,      only : bsn_cc
        integer, intent(in) :: iw, it, is
        real, intent(in) :: want
        integer :: j, irec
        real :: avail, take, rto, res_min, extracted, unmet, dmd
        type (hyd_output) :: hd
        external :: gwflow_pump_allo

        hd = hz
        take = 0.
        j = w620(iw)%trn(it)%src(is)%num
        select case (w620(iw)%trn(it)%src(is)%typ)

        case ("osrc")
          irec = w620(iw)%trn(it)%osrc_rec(is)
          if (irec > 0) then
            select case (recall(irec)%typ)
            case (1);  hd = recall(irec)%hd(time%day,time%yrs)
            case (2);  hd = recall(irec)%hd(time%mo,time%yrs)
            case (3);  hd = recall(irec)%hd(1,time%yrs)
            end select
            take = min(want, max(0., hd%flo))
            if (hd%flo > 0.) hd = (take / hd%flo) * hd
          end if

        case ("osrc_a")
          irec = w620(iw)%trn(it)%osrc_aa(is)
          if (irec > 0) then
            hd = exco(irec)
            take = min(want, max(0., hd%flo))
            if (hd%flo > 0.) hd = (take / hd%flo) * hd
          end if

        case ("cha")       !called from sd_channel_control3: ht2 is the channel flow
          avail = max(0., ht2%flo - w620(iw)%trn(it)%src(is)%wdraw_lim * 86400.)
          take = min(want, avail)              !62.0.0 already partial for channels
          if (take > 0. .and. ht2%flo > 0.) then
            rto = take / ht2%flo
            hd = rto * ht2
            ht2 = (1. - rto) * ht2
          end if

        case ("res")
          res_min = w620(iw)%trn(it)%src(is)%wdraw_lim * res_ob(j)%pvol
          avail = max(0., res(j)%flo - res_min)
          take = w620_take (want, avail)
          if (take > 0. .and. res(j)%flo > 0.) then
            rto = take / res(j)%flo
            hd = rto * res(j)
            res(j) = (1. - rto) * res(j)
          end if

        case ("aqu")
          if (bsn_cc%gwflow == 0) then
            if (w620(iw)%trn(it)%src(is)%wdraw_lim > 0.) then     !620 fix 2: max depth to water table (m)
              avail = (w620(iw)%trn(it)%src(is)%wdraw_lim - aqu_d(j)%dep_wt) * aqu_dat(j)%spyld
              avail = max(0., avail * 10000. * aqu_prm(j)%area_ha)
            else
              avail = max(0., 10. * aqu_prm(j)%area_ha * aqu_d(j)%stor)   !m3 = 10 * ha * mm
            end if
            take = w620_take (want, avail)
            if (take > 0.) then
              rto = min(1., (take / (10. * aqu_prm(j)%area_ha)) / max(aqu_d(j)%stor, 1.e-6))   !620 fix 2
              hd%flo = take
              hd%no3 = rto * aqu_d(j)%no3_st
              hd%solp = rto * aqu_d(j)%minp
              aqu_d(j)%stor = aqu_d(j)%stor - take / (10. * aqu_prm(j)%area_ha)
              aqu_d(j)%no3_st = (1. - rto) * aqu_d(j)%no3_st
              aqu_d(j)%minp = (1. - rto) * aqu_d(j)%minp
            end if
          else
            !! gwflow: pumping cells are looked up by the HRU that receives the water
            !! (620 fix: 62.0.0 passed the transfer number)
            if (w620(iw)%trn(it)%rcv%typ == "hru") then
              extracted = 0.
              unmet = 0.
              dmd = want
              call gwflow_pump_allo (w620(iw)%trn(it)%rcv%num, dmd, extracted, unmet)
              take = max(0., min(want, extracted))
              hd%flo = take
            else
              call warn_typ ("gwflow aquifer source for receiver", w620(iw)%trn(it)%rcv%typ)
            end if
          end if

        case ("unl")
          take = want
          hd%flo = take
        end select

        w620(iw)%trn(it)%s_wdr(is) = w620(iw)%trn(it)%s_wdr(is) + take
        w620(iw)%trn(it)%s_unm(is) = w620(iw)%trn(it)%s_unm(is) + (want - take)
        w620(iw)%trn(it)%h_tot = w620(iw)%trn(it)%h_tot + hd
        w620(iw)%trn(it)%unmet_m3 = max(0., w620(iw)%trn(it)%unmet_m3 - take)   !620 fix 4
      end subroutine w620_withdraw

      real function w620_take (want, avail)
        real, intent(in) :: want, avail
        if (w620_partial) then
          w620_take = min(want, avail)
        else
          w620_take = 0.
          if (want < avail) w620_take = want            !62.0.0: all or nothing
        end if
      end function w620_take

!! ---------------------------------------------------------------------
!! daily output: wallo620_day.txt (one line per transfer object)
!! ---------------------------------------------------------------------
      subroutine w620_write_day
        use time_module, only : time
        integer :: iw, it, is
        if (.not. w620_on) return
        if (.not. out_open) then
          open (w620_unit, file="wallo620_day.txt", recl=2000)
          write (w620_unit,'(a)') "  jday   mon   day    yr  wro  trn    trn_typ   rcv_typ rcv_num" //               &
            "       demand_m3     withdrawn_m3        unmet_m3  | per source: typ num demand withdrawn unmet (m3)"
          out_open = .true.
        end if
        do iw = 1, size(w620)
          do it = 1, w620(iw)%trn_obs
            write (w620_unit,'(4i6,2i5,2a11,i8,3f16.2,a3,*(a8,i5,3f14.2))') time%day, time%mo, time%day_mo,     &
              time%yrc, iw, it, trim(w620(iw)%trn(it)%trn_typ), trim(w620(iw)%trn(it)%rcv%typ),                   &
              w620(iw)%trn(it)%rcv%num, w620(iw)%trn(it)%trn_flo, w620(iw)%trn(it)%withdr_tot,                    &
              w620(iw)%trn(it)%unmet_m3, "  |",                                                                   &
              (trim(w620(iw)%trn(it)%src(is)%typ), w620(iw)%trn(it)%src(is)%num, w620(iw)%trn(it)%s_dmd(is),     &
               w620(iw)%trn(it)%s_wdr(is), w620(iw)%trn(it)%s_unm(is), is = 1, w620(iw)%trn(it)%src_num)
          end do
        end do
      end subroutine w620_write_day

      end module wallo620_module
