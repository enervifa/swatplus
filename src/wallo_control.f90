!! ----------------------------------------------------------------------------
!! Modified by Eliana (The University of Sydney), 2026-12-08: paddy <-> water allocation bridge v0.12
!! (changes commented 'paddy-wallo' or 'w620'; full diff in git history).
!! Original: SWAT+ 62.0.1, https://github.com/swat-model/swatplus, GNU LGPL 2.1.
!! ----------------------------------------------------------------------------
      subroutine wallo_control (ipod)
      
      use water_allocation_module
      use hydrograph_module
      use constituent_mass_module
      use maximum_data_module
      use paddy_wallo_module, only : pw_pou_delivered
      
      implicit none 

      integer, intent (inout) :: ipod       !point of diversion number
      integer :: ipou                       !place of use number
      integer :: ipous                      !counter for place of use number
      integer :: ipods                      !counter for point of diversion
      integer :: ipoud = 0                  !place of use counter for each POD
      integer :: ipodu = 0                  !point of diversion counter for each POU
      integer :: ipor = 0                   !point of receiving object number
      integer :: ipodg = 0                  !POD number (global) used for compensation
      integer :: k = 0                      !counter
      
      !! paddy-wallo bridge (H6a): POU numbers and POD positions are now taken from
      !! pod(ipod)%pou(:) consistently, and each POU is delivered once per day.
      
      !! withdraw from POD for each POU
      do ipous = 1, pod(ipod)%pous
        ipou = pod(ipod)%pou(ipous)%num
        ipods = pod(ipod)%pou(ipous)%pod_num
        if (pou(ipou)%pod(ipods)%wdraw_cur < pou(ipou)%pod(ipods)%wdraw_max * 86400.) then
          wallo_comp = "n"
          call wallo_withdraw (ipod, ipous)
        end if
      end do
        
      !! check if all PODs are finished for each POU served by this POD
      !! (was: do ipou = 1, pod(ipod)%pous -- a position used as a POU number)
      do ipous = 1, pod(ipod)%pous
        ipou = pod(ipod)%pou(ipous)%num
        pou(ipou)%fin = "y"
        do ipodu = 1, pou(ipou)%pods
          if (pou(ipou)%pod(ipodu)%fin == "n") then
            pou(ipou)%fin = "n"
            exit
          end if
        end do
      end do

      !! check if compensation is needed for unmet duty
      do ipous = 1, pod(ipod)%pous
        ipou = pod(ipod)%pou(ipous)%num
        if (pou(ipou)%fin == "y") then
          !! if total delivery is less than total duty, then check each POD for compensation
          if (poud_met(ipou)%duty_tot%deliv < poud_met(ipou)%duty_tot%duty) then
            do ipodu = 1, pou(ipou)%pods
              if (pou(ipou)%pod(ipodu)%comp == "y") then
                if (pou(ipou)%pod(ipodu)%wdraw_cur < pou(ipou)%pod(ipodu)%wdraw_max * 86400.) then
                  !! wallo_withdraw needs the POD number and this POU's position in that POD
                  ipodg = pou(ipou)%pod(ipodu)%num
                  ipoud = 0
                  if (ipodg > 0 .and. ipodg <= db_mx%wallo_pod) then
                    do k = 1, pod(ipodg)%pous
                      if (pod(ipodg)%pou(k)%num == ipou) then
                        ipoud = k
                        exit
                      end if
                    end do
                  end if
                  if (ipoud > 0) then
                    wallo_comp = "y"
                    call wallo_withdraw (ipodg, ipoud)
                  end if
                end if
              end if
            end do
          end if
        end if
      end do
      
      !! deliver to POUs and PORs - only POUs served by this POD, once per day
      do ipous = 1, pod(ipod)%pous
        ipou = pod(ipod)%pou(ipous)%num
        if (pou(ipou)%fin == "y" .and. .not. pw_pou_delivered(ipou)) then
          !! deliver water to POU
          call wallo_pou_deliv (ipou)
            
          !! return to receiving objects and update water and constituent mass
          call wallo_return (ipou)
          pw_pou_delivered(ipou) = .true.
        end if
      end do
      
      return
      end subroutine wallo_control