# -----------------------------------------------------------------------------
# place_tdl.tcl : fixed placement of the two fine delay lines
#
# Add this file to the CONSTRAINTS set (Add Sources -> Add or create
# constraints -> add place_tdl.tcl). Vivado treats a .tcl file there as an
# "unmanaged" constraint, so loops are allowed. Then, in the Tcl console:
#     set_property USED_IN_SYNTHESIS false [get_files place_tdl.tcl]
# so it only runs during implementation.
#
# For each channel:  CARRY4[i]  -> SLICE_X<x>Y<y0+i>   (BEL CARRY4)
#                    q1_r_reg[k] -> SLICE_X<x>Y<y0+k/4> (BEL AFF/BFF/CFF/DFF)
# so tap k is captured by the flip-flop right next to it.
#
# xc7z010: SLICE_X0..X43, Y0..Y99 (two clock regions of 50 rows). A 96-block
# chain needs 96 free rows in one column: check the columns in
# Window -> Device after synthesis and change START_X / STOP_X / Y0 if needed.
# -----------------------------------------------------------------------------
set START_X 20
set STOP_X  22
set Y0      2

proc place_tdl {chan x y0} {
  set c4 [lsort -dictionary [get_cells -quiet -hier -filter "REF_NAME == CARRY4 && NAME =~ *${chan}/u_tdl/*"]]
  set ff [lsort -dictionary [get_cells -quiet -hier -filter "NAME =~ *${chan}/u_tdl/q1_r_reg*"]]
  if {[llength $c4] == 0} {
    puts "place_tdl: WARNING no CARRY4 cells found for $chan (nothing placed)"
    return
  }
  set bels {AFF BFF CFF DFF}
  for {set i 0} {$i < [llength $c4]} {incr i} {
    set c [lindex $c4 $i]
    set_property BEL CARRY4 $c
    set_property LOC SLICE_X${x}Y[expr {$y0 + $i}] $c
  }
  for {set k 0} {$k < [llength $ff]} {incr k} {
    set c [lindex $ff $k]
    set_property BEL [lindex $bels [expr {$k % 4}]] $c
    set_property LOC SLICE_X${x}Y[expr {$y0 + $k / 4}] $c
  }
  puts "place_tdl: $chan -> [llength $c4] CARRY4 + [llength $ff] FF at SLICE_X${x}Y${y0}+"
}

place_tdl u_ch_start $START_X $Y0
place_tdl u_ch_stop  $STOP_X  $Y0
