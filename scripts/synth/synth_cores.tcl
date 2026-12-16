# ============================================================================
# Out-of-context Vivado synthesis of both convolution cores.
# Reports DSP / LUT / FF usage and timing (WNS) for each core.
#
# Run from the repository root (or anywhere):
#     vivado -mode batch -source scripts/synth/synth_cores.tcl
# Optional: -tclargs <part> <clock_period_ns>
#     default part  xc7z010clg400-1 (EBAZ4205), default period 5.5 ns
# Reports are written to build/synth/ (not committed):
#     <core>_utilization.rpt, <core>_timing.rpt, summary.txt
# Expected: DSP48E1 = 9 for each core, WNS >= 0 (timing met).
# ============================================================================
set part   [expr {[llength $argv] > 0 ? [lindex $argv 0] : "xc7z010clg400-1"}]
set period [expr {[llength $argv] > 1 ? [lindex $argv 1] : 5.5}]
cd [file normalize [file join [file dirname [info script]] .. ..]]
set out    build/synth
file mkdir $out
set summary {}

foreach {top files} {
    conv3x3_systolic   {RTL/systolic_aray/systolic_pe.v RTL/systolic_aray/shift_delay.v RTL/systolic_aray/conv3x3_systolic.v}
    conv3x3_adder_tree {RTL/adder_tree/conv3x3_adder_tree.v}
} {
    create_project -in_memory -part $part
    read_verilog $files
    synth_design -top $top -part $part -mode out_of_context
    create_clock -period $period -name i_clk [get_ports i_clk]
    report_utilization     -file $out/${top}_utilization.rpt
    report_timing_summary  -file $out/${top}_timing.rpt
    set dsp [llength [get_cells -hier -filter {REF_NAME == DSP48E1}]]
    set util [report_utilization -return_string]
    regexp {Slice LUTs\*?\s*\|\s*(\d+)} $util -> lut
    regexp {Slice Registers\s*\|\s*(\d+)} $util -> ff
    set wns [get_property SLACK [lindex [get_timing_paths -setup -max_paths 1] 0]]
    lappend summary [format "%-16s DSP48E1 = %2d  LUT = %4d  FF = %4d  WNS = %s ns @ %s ns (%s)" \
        $top $dsp $lut $ff $wns $period [expr {$wns >= 0 ? "MET" : "VIOLATED"}]]
    close_project
}

set fh [open $out/summary.txt w]
puts "\n== synth_cores summary (part $part) =="
foreach line $summary { puts "== $line"; puts $fh $line }
close $fh
