!! ----------------------------------------------------------------------------
!! Modified by Eliana (The University of Sydney), 2026-12-08: paddy <-> water allocation bridge v0.12
!! (changes commented 'paddy-wallo' or 'w620'; full diff in git history).
!! Original: SWAT+ 62.0.1, https://github.com/swat-model/swatplus, GNU LGPL 2.1.
!! ----------------------------------------------------------------------------
      subroutine wallo_pou_deliv (ipou)
      
      use water_allocation_module
      use conditional_module
      use hydrograph_module
      use hru_module
      use time_module
      use sd_channel_module
      use plant_module
      use plant_data_module
      use constituent_mass_module
      use organic_mineral_mass_module
      use soil_module
      use paddy_wallo_module, only : paddy_wallo_distribute
      
      implicit none 

      integer, intent (in) :: ipou          !place of use number
      integer :: ipodu = 0                  !place of use daily duty number
      integer :: ipor = 0                   !point of receiving object number
      integer :: iob = 0                    !POD object number
      integer :: icha = 0                   !channel object number
      integer :: ird = 0                    !irrigation district number
      integer :: j = 0                      !hru number for irrigation
      integer :: jj = 0                     !
      integer :: id = 0                     !decision table id
      integer :: irdb = 0                   !irrigation farm/district number
      real :: water_avail = 0.      !m3     |water still available for irrigating each hru
      real :: rto = 0.              !ratio  |ratio of delivered vs amount in delivery object
    
      !! iob is the POU number to deliver - irr delivers to all hrus with a demand
      iob = pou(ipou)%typ_num
          select case (pou(ipou)%typ)
          !! irrigation transfer - set amount applied and runoff
          !! irrig(j)%demand,irrig(j)%applied, and irrig(j)%runoff are set in "irr_demand" action
          case ("irr")
            !! paddy-wallo bridge (H5): share the water delivered to this POU among its
            !! paddy and upland HRUs in proportion to demand (or paddies first), write it
            !! to irrig(j), or carry it to tomorrow if the HRU already ran today.
            !! Replaces a loop that used a stale hru index and never set irrig(j)%applied.
            call paddy_wallo_distribute (ipou)
            
            !! divert flow into the channel in sd_channel_control3
            case ("cha")
              icha = sd_ch(iob)%obj_no
              ob(icha)%trans = ob(icha)%trans + poud_om(ipou)%pods
            
            case ("res")
              !! reservoir transfer - maintain reservoir levels at a specified level or required transfer
                res(iob) = res(iob) + poud_om(ipou)%pods
            
            case ("aqu")
              !! aquifer transfer - maintain aquifer levels at a specified level or required transfer
              aqu(iob) = aqu(iob) + poud_om(ipou)%pods
              !! calculate water table depth
              
            case ("wtp")
              if (pou(ipou)%pods > 0) then
                !! wastewater treatment 
                wtp_om_stor(iob) = wtp_om_stor(iob) + poud_om(ipou)%pods
                !! compute outflow and concentrations
                call wallo_treatment (ipou)
              end if
              
            case ("use")
              if (pou(ipou)%pods > 0) then
                !! water use (domestic, industrial, commercial) 
                wuse_om_stor(iob) = wuse_om_stor(iob) + poud_om(ipou)%pods
                !! compute outflow and concentrations
                call wallo_use (ipou)
              end if
              
            case ("wtow")
              !! water tower storage - doesn't change concentrations or compute outflow
              wtow_om_stor(iob) = wtow_om_stor(iob) + poud_om(ipou)%pods
           
            case ("can")
              !! canal storage - compute outflow - change concentrations?
              canal_om_stor(iob) = canal_om_stor(iob) + poud_om(ipou)%pods
              !! compute losses - evap and seepage, and outflow
              call wallo_canal (iob)
              
            case ("orcv")
              !! outside receiving object
              orcv_om(iob) = orcv_om(iob) + poud_om(ipou)%pods
           
            end select
            
      return
      end subroutine wallo_pou_deliv