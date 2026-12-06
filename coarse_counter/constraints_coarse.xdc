# ===================== Coarse counter constraints (Red Pitaya STEMlab 125-14) =====================

# ---- ADC clock input (125 MHz LVDS -> Redpitaya-125-14-clk IP -> clk_250) ----
# Already in ../constraints_tdc.xdc. Keep these lines only if you build the
# coarse counter on its own; delete them if both XDC files are in the project.
set_property PACKAGE_PIN U18 [get_ports adc_clk_p_i]
set_property PACKAGE_PIN U19 [get_ports adc_clk_n_i]
set_property IOSTANDARD DIFF_HSTL_I_18 [get_ports {adc_clk_p_i adc_clk_n_i}]
create_clock -period 8.000 -name adc_clk [get_ports adc_clk_p_i]

# ---- adc_cdcs_o (clock-stabilisation output of the clock IP) ----
set_property PACKAGE_PIN V18 [get_ports adc_cdcs_o]
set_property IOSTANDARD LVCMOS18 [get_ports adc_cdcs_o]

# ---- Start / stop inputs on extension connector E1 (3.3 V) ----
# DIO0_P -> start, DIO1_P -> stop. Check the pins against the official
# Red Pitaya XDC for your board revision before generating a bitstream.
set_property PACKAGE_PIN G17 [get_ports start_in]
set_property PACKAGE_PIN H16 [get_ports stop_in]
set_property IOSTANDARD LVCMOS33 [get_ports {start_in stop_in}]

# Start/stop are asynchronous to clk_250; hit_sync handles them.
set_false_path -from [get_ports {start_in stop_in}]

# ---- AXI clock -> clk_250 crossing (ctrl bits and locked) ----
# ctrl_s1 is the first flop of a 2-FF synchroniser (ASYNC_REG).
set_false_path -to [get_pins -hier -filter {NAME =~ *ctrl_s1_reg*/D}]

# clk_250 -> AXI clock: status / t_start / t_stop / delta are read by the PS
# only after done = 1, when they are frozen. If the AXI register bank is
# clocked by the PS clock FCLK_CLK0 (clk_fpga_0), declare the two clock trees
# asynchronous. Skip this if the AXI bus runs on clk_125 from the clock IP.
set_clock_groups -asynchronous \
  -group [get_clocks -include_generated_clocks adc_clk] \
  -group [get_clocks -include_generated_clocks clk_fpga_0]
