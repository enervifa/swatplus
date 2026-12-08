!! ----------------------------------------------------------------------------
!! Modified by Eliana (The University of Sydney), 2026-12-08: paddy <-> water allocation bridge v0.12
!! (changes commented 'paddy-wallo' or 'w620'; full diff in git history).
!! Original: SWAT+ 62.0.1, https://github.com/swat-model/swatplus, GNU LGPL 2.1.
!! ----------------------------------------------------------------------------
      subroutine wallo_withdraw (ipod, ipou)
      
      use water_allocation_module
      use hydrograph_module
      use constituent_mass_module
      use aquifer_module
      use reservoir_module
      use time_module
      use recall_module
      
      implicit none 

      integer, intent (in):: ipod         !point of diversion number
      integer, intent (in) :: ipou        !place of use number
      integer :: pod_num                  !point of diversion number for each place of use number (ipou)
      integer :: pou_num                  !place of use number for each point of diversion number (ipou)
      integer :: j = 0              !none       |source (delivery) object number
      real :: res_min = 0.          !m3         |min reservoir volume for withdrawal
      real :: can_min = 0.          !m3         |min canal volume for withdrawal
      real :: cha_min = 0.          !m3         |minimum allowable flow in channel for withdrawal
      real :: wtow_min = 0.         !m3         |minimum allowable storage in water tower for withdrawal
      real :: rto = 0.              !none       |ratio of water withdrawn to available water in the PODl
      real :: wdraw_max = 0.        !m3         |maximum water that can be withdrawn
        
      !! POD (source) object number from POD object
      j = pod(ipod)%typ_num
      
      !! POD number from delivery object, pou number from loop in wallo_control
      !! paddy-wallo bridge (H6b): ipou is this POU's POSITION in pod(ipod)%pou(:);
      !! look up the POU number and the POD's position in that POU before using them
      pod_num = pod(ipod)%pou(ipou)%pod_num
      pou_num = pod(ipod)%pou(ipou)%num
      
      !! set the duty or compensation for the POD - if compensation, then duty is umet duty for the POU
      if (wallo_comp == "y") then
        !! paddy-wallo fix (comp): a compensating POD supplies what the POU still lacks (total duty
        !! minus total delivery), as the comment above says. 62.0.1 used this POD's own duty minus its
        !! own delivery, which is 0 for a backup POD (frac 0), so compensation never delivered water.
        wdraw_max = poud_met(pou_num)%duty_tot%duty - poud_met(pou_num)%duty_tot%deliv
      else
        wdraw_max = pou(pou_num)%pod(pod_num)%duty
      end if
      wdraw_max = max(0., wdraw_max)
      
      !! zero out the withdrawal for the POD
      outflo_om = hz
      
      !! check minimum storage/flow limits and withdraw water from each POD
      select case (pod(ipod)%typ)
      
      !! unlimited source - unlimited water, no constituents, no minimum storage/flow limits
      case ("unl")
        outflo_om = hz
        !! paddy-wallo bridge (H6b): duty already includes the POD fraction (was frac * duty)
        outflo_om%flo = wdraw_max
        
      !! outside the basin source
      case ("osrc")
        !! check if withdrawal takes storage below the minimum
        if (osrc_om(j)%flo > 0.) then
          outflo_om%flo = pou(pou_num)%pod(pod_num)%frac * osrc_om(j)%flo
          !! convert concentration to mass
          call hyd_convert_conc_to_mass (outflo_om)
          osrc(j)%wdraw = osrc(j)%wdraw + (1. - pou(pou_num)%pod(pod_num)%frac) * osrc_om(j)%flo
        end if
      
      case ("wtow")
        wtow_min = pou(pou_num)%pod(pod_num)%const_min * wtow_om_stor(j)%flo
        !! check if withdrawal takes storage below the minimum
        if (wtow_om_stor(j)%flo > wtow_min) then
          rto = wdraw_max / wtow_om_stor(j)%flo
          rto = Min(1., rto)
          rto = Max(0., rto)
          outflo_om = rto * wtow_om_stor(j)
          wtow_om_stor(j) = (1. - rto) * wtow_om_stor(j)
        end if
         
      !! divert flowing water from channel source
      case ("cha")
        !! cant compensate for channel flow
        if (wallo_comp == "n") then
          cha_min = pou(pou_num)%pod(pod_num)%const_min  !m3 = m3/s * 86400s/d
          !! don't divert when flow is below the minimum - cha_min
          if (ht2%flo > cha_min) then
            rto = wdraw_max / ht2%flo
            rto = Min(1., rto)
            rto = Max(0., rto)
            outflo_om = rto * ht2
            ht2%flo = (1. - rto) * ht2%flo
          end if
        end if
          
      !! canal source
      case ("can")
        can_min = pou(pou_num)%pod(pod_num)%const_min * canal_om_stor(j)%flo
        !! check if withdrawal takes storage below the minimum
        if (canal_om_stor(j)%flo >= can_min) then
          rto = wdraw_max / canal_om_stor(j)%flo
          rto = Min(1., rto)
          rto = Max(0., rto)
          outflo_om = rto * canal_om_stor(j)
          canal_om_stor(j) = (1. - rto) * canal_om_stor(j)
        end if
         
      !! reservoir source
      case ("res")
        res_min = pou(pou_num)%pod(pod_num)%const_min * res_ob(j)%pvol
        !! check if withdrawal takes storage below the minimum
        if (res(j)%flo > res_min) then
          rto = wdraw_max / res(j)%flo
          rto = Min(1., rto)
          rto = Max(0., rto)
          outflo_om = rto * res(j)
          res(j) = (1. - rto) * res(j)
        end if
         
      !! aquifer source
      case ("aqu") 
        if (aqu_d(j)%dep_wt < pou(pou_num)%pod(pod_num)%const_min) then
          !! only have flow, no3, and minp(solp) for aquifer
          rto =  (wdraw_max / (10. * aqu_prm(j)%area_ha)) / max(aqu_d(j)%stor, 1.e-6)     !mm = m3/(10.*ha)
          rto = Min(1., rto)
          rto = Max(0., rto)
          !! paddy-wallo bridge (H6b): compute the outflow BEFORE reducing storage
          outflo_om%flo = rto * aqu_d(j)%stor * 10. * aqu_prm(j)%area_ha
          outflo_om%no3 = rto * aqu_d(j)%no3_st * aqu_prm(j)%area_ha
          outflo_om%solp = rto * aqu_d(j)%minp * aqu_prm(j)%area_ha
          aqu_d(j)%stor = (1. - rto) * aqu_d(j)%stor
          aqu_d(j)%no3_st = (1. - rto) * aqu_d(j)%no3_st
          aqu_d(j)%minp = (1. - rto) * aqu_d(j)%minp
        end if
        
      !! gwflow source
      case ("gwf") 
        
      end select
      
      !! add to total flow delivered and om withdrawal for the POD
      poud_om(pou_num)%pod(pod_num) = poud_om(pou_num)%pod(pod_num) + outflo_om
      
      !! reset annual maximum withdrawals if decision table isn't used
      pou(pou_num)%pod(pod_num)%wdraw_cur = pou(pou_num)%pod(pod_num)%wdraw_cur + outflo_om%flo
            
      !! POD is finished - sum total withdrawal for the POU
      poud_om(pou_num)%pods = poud_om(pou_num)%pods + outflo_om
      pou(pou_num)%pod(pod_num)%fin = "y"
      
      !! add to total flow delivered and om withdrawal for the POU
      poud_met(pou_num)%pod(pod_num)%deliv = poud_met(pou_num)%pod(pod_num)%deliv + outflo_om%flo
      poud_met(pou_num)%duty_tot%deliv = poud_met(pou_num)%duty_tot%deliv + outflo_om%flo
      poud_om(pou_num)%pors = poud_om(pou_num)%pors + outflo_om
      
      !! add constituents withdrawn to total withdrawal for the POU
      
      return
      end subroutine wallo_withdraw
