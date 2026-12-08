!! Copyright (C) 2026 Eliana (The University of Sydney)
!! License: GNU LGPL version 2.1, the same as SWAT+ (see LICENSE in the repository root).
!! Part of a modified version of SWAT+ (https://github.com/swat-model/swatplus).
!! =====================================================================
!! paddy_wallo_core.f90 -- pure helpers for the paddy <-> WALLO bridge.
!! No SWAT+ module dependencies, so it compiles alone for unit tests:
!!   gfortran -c paddy_wallo_core.f90
!! Mirrored by tests/unit/paddy_wallo_reference.py -- keep both in step.
!! =====================================================================
      module paddy_wallo_core

      implicit none
      private
      public :: pw_paddy_demand_m3, pw_share, pw_to_mm

      contains

!! ---------------------------------------------------------------------
!! PURE HELPERS
!! ---------------------------------------------------------------------
      pure real function pw_paddy_demand_m3 (depth_mm, hmin_mm, hmax_mm, area_ha, eff, surq, gross)
        real, intent(in)    :: depth_mm, hmin_mm, hmax_mm, area_ha, eff, surq
        logical, intent(in) :: gross
        real :: net_m3, reach
        pw_paddy_demand_m3 = 0.
        if (hmax_mm <= 0. .or. depth_mm >= hmin_mm) return
        net_m3 = max(0., hmax_mm - depth_mm) * area_ha * 10.
        if (gross) then
          reach = max(eff * (1. - surq), 0.01)
          pw_paddy_demand_m3 = net_m3 / reach
        else
          pw_paddy_demand_m3 = net_m3
        end if
      end function pw_paddy_demand_m3

      !! split avail_m3 among n HRUs; out(i) <= dmd(i); sum(out) <= avail_m3
      pure subroutine pw_share (n, avail_m3, dmd, is_paddy, paddy_first, out)
        integer, intent(in)  :: n
        real,    intent(in)  :: avail_m3, dmd(n)
        logical, intent(in)  :: is_paddy(n), paddy_first
        real,    intent(out) :: out(n)
        real    :: left
        logical :: mask(n)
        out = 0.
        left = max(0., avail_m3)
        if (left <= 1.e-9) return
        if (paddy_first) then
          call pw_prop (n, dmd, is_paddy, left, out)
          mask = .not. is_paddy
          call pw_prop (n, dmd, mask, left, out)
        else
          mask = .true.
          call pw_prop (n, dmd, mask, left, out)
        end if
      end subroutine pw_share

      !! proportional share of water among the HRUs selected by mask
      pure subroutine pw_prop (n, dmd, mask, water, out)
        integer, intent(in)    :: n
        real,    intent(in)    :: dmd(n)
        logical, intent(in)    :: mask(n)
        real,    intent(inout) :: water, out(n)
        real    :: tot, frac
        integer :: i
        tot = sum(max(0., dmd), mask=mask)
        if (tot <= 1.e-9) return
        frac = min(1., water / tot)
        do i = 1, n
          if (mask(i)) then
            out(i) = max(0., dmd(i)) * frac
            water = water - out(i)
          end if
        end do
        water = max(0., water)
      end subroutine pw_prop

      pure subroutine pw_to_mm (deliv_m3, area_ha, eff, surq, applied_mm, runoff_mm)
        real, intent(in)  :: deliv_m3, area_ha, eff, surq
        real, intent(out) :: applied_mm, runoff_mm
        real :: mm
        applied_mm = 0.
        runoff_mm = 0.
        if (area_ha <= 0.) return
        mm = deliv_m3 / (area_ha * 10.)
        applied_mm = mm * eff * (1. - surq)
        runoff_mm  = mm * eff * surq
      end subroutine pw_to_mm

      end module paddy_wallo_core
