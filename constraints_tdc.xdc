# ============ ADC clock input (125 MHz LVDS, feeds the Redpitaya clock IP / MMCM) ============
set_property PACKAGE_PIN U18 [get_ports adc_clk_p_i]
set_property PACKAGE_PIN U19 [get_ports adc_clk_n_i]
set_property IOSTANDARD DIFF_HSTL_I_18 [get_ports {adc_clk_p_i adc_clk_n_i}]
create_clock -period 8.000 -name adc_clk [get_ports adc_clk_p_i]

# ============ TDC measurement path ============
# clk_250 is used as DATA into the CARRY4 chain and sampled by clk_250_m45.
# This path is the measurement itself, so exclude it from timing.
set_false_path -to [get_pins -hier -filter {NAME =~ *u_dl/taps_q_reg*/D}]