# =============================================================================
# Full TDC on Red Pitaya STEMlab 125-14 (xc7z010clg400-1)
#
# Top module must be the block-design wrapper (design_1_wrapper), whose ports are:
#   adc_clk_p_i, adc_clk_n_i   -> clk_wiz_0 clk_in1_p/n (125 MHz)
#   adc_cdcs_o                 -> constant 1 (ADC clock duty-cycle stabiliser)
#   start_in, stop_in          -> full_tdc_top (external hits, used when test mode = 0)
# Delay-line placement (CARRY4 blocks one after another) is in tdl_placement.xdc,
# set USED_IN_SYNTHESIS false on that file.
# =============================================================================

# ---------------- ADC clock (125 MHz) -> clk_wiz_0 -> 250 MHz TDC clock ----------------
set_property PACKAGE_PIN U18 [get_ports adc_clk_p_i]
set_property PACKAGE_PIN U19 [get_ports adc_clk_n_i]
set_property IOSTANDARD DIFF_HSTL_I_18 [get_ports {adc_clk_p_i adc_clk_n_i}]
# clk_wiz_0 also creates this clock in its own XDC; an "overriding clock" warning is harmless
create_clock -period 8.000 -name adc_clk [get_ports adc_clk_p_i]

# adc_cdcs_o* matches both a scalar port and a 1-bit bus port (adc_cdcs_o[0])
set_property PACKAGE_PIN V18 [get_ports adc_cdcs_o*]
set_property IOSTANDARD LVCMOS18 [get_ports adc_cdcs_o*]
set_property SLEW FAST [get_ports adc_cdcs_o*]
set_property DRIVE 8 [get_ports adc_cdcs_o*]

# ---------------- external hit inputs, extension connector E1 ----------------
set_property PACKAGE_PIN G17 [get_ports start_in]
set_property PACKAGE_PIN H16 [get_ports stop_in]
set_property IOSTANDARD LVCMOS33 [get_ports {start_in stop_in}]
set_property PULLDOWN true [get_ports {start_in stop_in}]

# Hits are asynchronous: their timing is what the TDC measures, not a timing path.
set_false_path -from [get_ports {start_in stop_in}]

# ---------------- clock domains ----------------
# Group 1: adc_clk and everything derived from it (clk_wiz_0 -> 250 MHz TDC clock)
# Group 2: clk_fpga_0 (FCLK_CLK0, 50 MHz AXI) and everything derived from it,
#          including the test-signal clocks of clk_wiz_1 and clk_wiz_2.
# The test signals enter the delay lines as data, and all control/status
# crossings use 2-FF synchronisers or registers that are static while read.
set_clock_groups -asynchronous \
  -group [get_clocks -include_generated_clocks -of_objects [get_ports adc_clk_p_i]] \
  -group [get_clocks -include_generated_clocks clk_fpga_0]

# pulse_pair: START (clk_out4) -> STOP (clk_out5) handoff. Both come from clk_wiz_2,
# but the fine phase shift moves clk_out5 at run time, so this path is not timed.
set_false_path -from [get_cells -hier -filter {NAME =~ *pulse_pair*/start_o_reg}] \
               -to   [get_cells -hier -filter {NAME =~ *pulse_pair*/s_p_reg}]
