## =============================================================================
## project_top.xdc  --  Basys 3 Pin Constraints + Timing for the
##                      Real-Time Video Capture & Processing System
##
## TARGET BOARD : Digilent Basys 3  (Artix-7 xc7a35tcpg236)
##
## ─────────────────────────────────────────────────────────────────────────────
## NOTE on cam_pclk routing ("IO Clock Placer failed")
##
## None of the Basys 3 Pmod pins (JA/JB/JC) on the xc7a35tcpg236 package is a
## clock-capable I/O (MRCC/SRCC).  The OV7670's PCLK output therefore has to
## come in on a regular HR I/O pin and be routed through a global buffer
## (BUFG) rather than a dedicated clock route.  Vivado emits an "IO Clock
## Placer failed" error unless we tell it that this is OK with:
##
##     set_property CLOCK_DEDICATED_ROUTE FALSE [get_nets cam_pclk_IBUF]
##
## At a 12 MHz PCLK rate, the slightly higher jitter of a non-dedicated
## clock route is completely acceptable.
## =============================================================================

## ─────────────────────────────────────────────────────────────────────────────
## 1. System clock (100 MHz on-board oscillator, pin W5)
## ─────────────────────────────────────────────────────────────────────────────
set_property -dict { PACKAGE_PIN W5    IOSTANDARD LVCMOS33 } [get_ports clk100]
create_clock -add -name sys_clk_pin -period 10.00 -waveform {0 5} [get_ports clk100]

## ─────────────────────────────────────────────────────────────────────────────
## 2. Push-buttons
##    btnC = centre button = global reset           (U18)
##    btnU = top    button = slow-XCLK debug mode   (T18)
## ─────────────────────────────────────────────────────────────────────────────
set_property -dict { PACKAGE_PIN U18   IOSTANDARD LVCMOS33 } [get_ports btnC]
set_property -dict { PACKAGE_PIN T18   IOSTANDARD LVCMOS33 } [get_ports btnU]

## ─────────────────────────────────────────────────────────────────────────────
## 3. Slide switches SW[1:0]  --  selects image filter
##    00=Raw  01=Greyscale  10=Inversion  11=Threshold
## ─────────────────────────────────────────────────────────────────────────────
set_property -dict { PACKAGE_PIN V17   IOSTANDARD LVCMOS33 } [get_ports {sw[0]}]
set_property -dict { PACKAGE_PIN V16   IOSTANDARD LVCMOS33 } [get_ports {sw[1]}]

## ─────────────────────────────────────────────────────────────────────────────
## 4. Status LED LD0  --  HIGH once camera SCCB init has completed
## ─────────────────────────────────────────────────────────────────────────────
set_property -dict { PACKAGE_PIN U16   IOSTANDARD LVCMOS33 } [get_ports led_ready]

## ─────────────────────────────────────────────────────────────────────────────
## 5. Debug LEDs LD1-LD9  (currently tied off inside the RTL)
##    Optional bring-up wiring (re-enable inside project_top.v):
##      LD1 = clk100  heartbeat       LD2 = clk_25m heartbeat
##      LD3 = cam_pclk heartbeat       LD4 = VSYNC live
##      LD5 = HREF live                LD6 = cam_rst_n (expect HIGH)
##      LD7 = cam_pwdn (expect LOW)    LD8 = cam_init_done
##      LD9 = mirror of slow-XCLK debug output
## ─────────────────────────────────────────────────────────────────────────────
set_property -dict { PACKAGE_PIN E19   IOSTANDARD LVCMOS33 } [get_ports {dbg_leds[0]}]
set_property -dict { PACKAGE_PIN U19   IOSTANDARD LVCMOS33 } [get_ports {dbg_leds[1]}]
set_property -dict { PACKAGE_PIN V19   IOSTANDARD LVCMOS33 } [get_ports {dbg_leds[2]}]
set_property -dict { PACKAGE_PIN W18   IOSTANDARD LVCMOS33 } [get_ports {dbg_leds[3]}]
set_property -dict { PACKAGE_PIN U15   IOSTANDARD LVCMOS33 } [get_ports {dbg_leds[4]}]
set_property -dict { PACKAGE_PIN U14   IOSTANDARD LVCMOS33 } [get_ports {dbg_leds[5]}]
set_property -dict { PACKAGE_PIN V14   IOSTANDARD LVCMOS33 } [get_ports {dbg_leds[6]}]
set_property -dict { PACKAGE_PIN V13   IOSTANDARD LVCMOS33 } [get_ports {dbg_leds[7]}]
set_property -dict { PACKAGE_PIN V3    IOSTANDARD LVCMOS33 } [get_ports {dbg_leds[8]}]

## ─────────────────────────────────────────────────────────────────────────────
## 6. VGA connector  --  HSYNC/VSYNC + 4-bit-per-channel RGB
##    (Pin assignments per Basys 3 reference manual, Fig. 11)
## ─────────────────────────────────────────────────────────────────────────────
set_property -dict { PACKAGE_PIN P19   IOSTANDARD LVCMOS33 } [get_ports vga_hs]
set_property -dict { PACKAGE_PIN R19   IOSTANDARD LVCMOS33 } [get_ports vga_vs]

## VGA Red
set_property -dict { PACKAGE_PIN N19   IOSTANDARD LVCMOS33 } [get_ports {vga_r[3]}]
set_property -dict { PACKAGE_PIN H19   IOSTANDARD LVCMOS33 } [get_ports {vga_r[2]}]
set_property -dict { PACKAGE_PIN J19   IOSTANDARD LVCMOS33 } [get_ports {vga_r[1]}]
set_property -dict { PACKAGE_PIN G19   IOSTANDARD LVCMOS33 } [get_ports {vga_r[0]}]

## VGA Green
set_property -dict { PACKAGE_PIN D17   IOSTANDARD LVCMOS33 } [get_ports {vga_g[3]}]
set_property -dict { PACKAGE_PIN G17   IOSTANDARD LVCMOS33 } [get_ports {vga_g[2]}]
set_property -dict { PACKAGE_PIN H17   IOSTANDARD LVCMOS33 } [get_ports {vga_g[1]}]
set_property -dict { PACKAGE_PIN J17   IOSTANDARD LVCMOS33 } [get_ports {vga_g[0]}]

## VGA Blue
set_property -dict { PACKAGE_PIN J18   IOSTANDARD LVCMOS33 } [get_ports {vga_b[3]}]
set_property -dict { PACKAGE_PIN K18   IOSTANDARD LVCMOS33 } [get_ports {vga_b[2]}]
set_property -dict { PACKAGE_PIN L18   IOSTANDARD LVCMOS33 } [get_ports {vga_b[1]}]
set_property -dict { PACKAGE_PIN N18   IOSTANDARD LVCMOS33 } [get_ports {vga_b[0]}]

## ─────────────────────────────────────────────────────────────────────────────
## 7. OV7670 camera -- control & sync signals (Pmod header pins)
##    PULLDOWN TRUE on VSYNC/HREF/PCLK so the inputs idle LOW when the
##    camera is unpowered or disconnected -- prevents spurious activity.
## ─────────────────────────────────────────────────────────────────────────────
set_property -dict { PACKAGE_PIN A14   IOSTANDARD LVCMOS33                } [get_ports sio_c]      ;# SCCB clock
set_property -dict { PACKAGE_PIN A15   IOSTANDARD LVCMOS33                } [get_ports sio_d]      ;# SCCB data
set_property -dict { PACKAGE_PIN B15   IOSTANDARD LVCMOS33  PULLDOWN TRUE } [get_ports cam_vsync]  ;# VSYNC
set_property -dict { PACKAGE_PIN A17   IOSTANDARD LVCMOS33  PULLDOWN TRUE } [get_ports cam_href]   ;# HREF
set_property -dict { PACKAGE_PIN A16   IOSTANDARD LVCMOS33  PULLDOWN TRUE } [get_ports cam_pclk]   ;# PCLK
set_property -dict { PACKAGE_PIN C15   IOSTANDARD LVCMOS33                } [get_ports cam_xclk]   ;# XCLK -> camera
set_property -dict { PACKAGE_PIN P18   IOSTANDARD LVCMOS33                } [get_ports cam_rst_n]  ;# RESET#
set_property -dict { PACKAGE_PIN R18   IOSTANDARD LVCMOS33                } [get_ports cam_pwdn]   ;# PWDN

## ─────────────────────────────────────────────────────────────────────────────
## 8. OV7670 pixel data bus D[7:0]
## ─────────────────────────────────────────────────────────────────────────────
set_property -dict { PACKAGE_PIN P17   IOSTANDARD LVCMOS33 } [get_ports {cam_d[0]}] ;# D0
set_property -dict { PACKAGE_PIN N17   IOSTANDARD LVCMOS33 } [get_ports {cam_d[1]}] ;# D1
set_property -dict { PACKAGE_PIN M19   IOSTANDARD LVCMOS33 } [get_ports {cam_d[2]}] ;# D2
set_property -dict { PACKAGE_PIN M18   IOSTANDARD LVCMOS33 } [get_ports {cam_d[3]}] ;# D3
set_property -dict { PACKAGE_PIN L17   IOSTANDARD LVCMOS33 } [get_ports {cam_d[4]}] ;# D4
set_property -dict { PACKAGE_PIN K17   IOSTANDARD LVCMOS33 } [get_ports {cam_d[5]}] ;# D5
set_property -dict { PACKAGE_PIN C16   IOSTANDARD LVCMOS33 } [get_ports {cam_d[6]}] ;# D6
set_property -dict { PACKAGE_PIN B16   IOSTANDARD LVCMOS33 } [get_ports {cam_d[7]}] ;# D7

## ─────────────────────────────────────────────────────────────────────────────
## 9. PCLK clock declaration  +  non-dedicated routing override
##    PCLK is ~12 MHz → period = 83.33 ns.  We declare it as a clock so that
##    Vivado runs timing analysis on the cam_pclk-domain paths, then disable
##    the dedicated-clock-route requirement (since the Pmod pin is not MRCC).
## ─────────────────────────────────────────────────────────────────────────────
create_clock -add -name cam_pclk_clk -period 83.33 -waveform {0 41.67} [get_ports cam_pclk]
set_property CLOCK_DEDICATED_ROUTE FALSE [get_nets cam_pclk_IBUF]

## ─────────────────────────────────────────────────────────────────────────────
## 10. False paths across clock-domain boundaries
##     The frame-buffer BRAM straddles the cam_pclk and clk_25m domains.
##     There is no clock-domain-crossing flag to handshake -- we just
##     accept the possibility of a torn line, which is invisible at 30 fps.
##     Declaring these paths as false_path stops the timing analyser from
##     trying (and failing) to close timing between them.
## ─────────────────────────────────────────────────────────────────────────────
set_false_path -from [get_clocks cam_pclk_clk] \
               -to   [get_clocks -of_objects [get_pins mmcm_inst/CLKOUT0]]
set_false_path -from [get_clocks -of_objects [get_pins mmcm_inst/CLKOUT0]] \
               -to   [get_clocks cam_pclk_clk]

## cam_init_done is quasi-static (transitions once, then stays HIGH).
## We let it cross from clk100 to cam_pclk without a synchroniser.
set_false_path -from [get_clocks sys_clk_pin] \
               -to   [get_clocks cam_pclk_clk]

## MMCM LOCKED → reset net.  Pin-based set_false_path avoids the
## net-type error you get with the more usual -from/-to form.
set_false_path -through [get_pins mmcm_inst/LOCKED]
