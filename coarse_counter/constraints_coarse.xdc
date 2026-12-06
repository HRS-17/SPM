##############################################################################
# REDPITAYA-125-14 CONSTRAINTS - COARSE COUNTER (SPM/coarse_counter)
#
# Based on dspsandbox/FPGA-Notes-for-Scientists sdc/redpitaya-125-14.xdc,
# itself a simplified version of RedPitaya-FPGA/sdc/red_pitaya.xdc.
# Only the ports used by the block design are kept.
#
# TOP MODULE MUST BE THE BLOCK-DESIGN WRAPPER (e.g. design_1_wrapper),
# not coarse_tdc_top. Sources -> right-click the wrapper -> Set as Top.
# Expected top-level ports (names must match the block design exactly):
#   adc_clk_p_i, adc_clk_n_i, adc_cdcs_o, start_in, stop_in, DDR_*, FIXED_IO_*
#   (+ test_start_o, test_stop_o if the external loopback is used)
# If status / t_start / t_stop / delta / ctrl show up as I/O ports, the wrong
# module is the top or those pins were made external.
#
# AXI side (PS M_AXI_GP0, SmartConnect, register bank) runs on FCLK_CLK0
# (clk_fpga_0, 50 MHz here); the TDC runs on clk_250 from the clock IP.
##############################################################################

#### ADC clock (125 MHz LVDS -> Redpitaya-125-14-clk IP -> clk_250)
set_property IOSTANDARD DIFF_HSTL_I_18 [get_ports adc_clk_*_i]
set_property PACKAGE_PIN U18           [get_ports adc_clk_p_i]
set_property PACKAGE_PIN U19           [get_ports adc_clk_n_i]

## ADC clock stabilizer (driven high by the clock IP)
set_property IOSTANDARD LVCMOS18 [get_ports adc_cdcs_o]
set_property PACKAGE_PIN V18     [get_ports adc_cdcs_o]
set_property SLEW       FAST     [get_ports adc_cdcs_o]
set_property DRIVE      8        [get_ports adc_cdcs_o]


#### Expansion connector E1: TDC hit inputs (3.3 V LVCMOS, never above 3.3 V)
## DIO0_P (exp_p_io[0]) -> start,  DIO1_P (exp_p_io[1]) -> stop
set_property IOSTANDARD LVCMOS33 [get_ports {start_in stop_in}]
set_property PACKAGE_PIN G17     [get_ports start_in]
set_property PACKAGE_PIN H16     [get_ports stop_in]
## Keep the inputs low when nothing is connected, so there are no false hits
set_property PULLDOWN   TRUE     [get_ports {start_in stop_in}]


## Optional external loopback outputs of the built-in test-pulse generator.
## To use them: make test_start_o / test_stop_o external in the block design
## (names exactly test_start_o, test_stop_o), uncomment the lines below, and
## put jumper wires DIO2_P -> DIO0_P and DIO3_P -> DIO1_P on connector E1.
## Leave them commented if you only use the internal test mode (ctrl[2] = 1).
## DIO2_P (exp_p_io[2]) -> test_start_o,  DIO3_P (exp_p_io[3]) -> test_stop_o
#set_property IOSTANDARD LVCMOS33 [get_ports {test_start_o test_stop_o}]
#set_property PACKAGE_PIN J18     [get_ports test_start_o]
#set_property PACKAGE_PIN K17     [get_ports test_stop_o]
#set_property SLEW       FAST     [get_ports {test_start_o test_stop_o}]
#set_property DRIVE      8        [get_ports {test_start_o test_stop_o}]
#set_false_path -to [get_ports {test_start_o test_stop_o}]


#### Clock constraints
create_clock -period 8.000 -name adc_clk [get_ports adc_clk_p_i]


#### Clock-domain crossings
## Start/stop are asynchronous to clk_250 (hit_sync synchronises them)
set_false_path -from [get_ports {start_in stop_in}]

## AXI (FCLK_CLK0) -> clk_250: first flop of the 2-FF ctrl synchroniser
set_false_path -to [get_pins -hier -filter {NAME =~ *ctrl_s1_reg*/D}]

## FCLK_CLK0 tree (AXI, SmartConnect, register bank) and the ADC-clock tree
## (clk_125 / clk_250 / clk_250_m45) are unrelated. Status registers are read
## only after done = 1, when they are frozen.
set_clock_groups -asynchronous \
  -group [get_clocks -include_generated_clocks -of_objects [get_ports adc_clk_p_i]] \
  -group [get_clocks -include_generated_clocks clk_fpga_0]
