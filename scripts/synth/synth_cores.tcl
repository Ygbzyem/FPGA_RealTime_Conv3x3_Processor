# ============================================================================
# Out-of-context Vivado synthesis of both convolution cores.
# Reports DSP / LUT / FF usage and timing for each core.
#
# Run from the repository root:
#     vivado -mode batch -source scripts/synth/synth_cores.tcl
# Optional: -tclargs <part> <clock_period_ns>
#     default part  xc7z010clg400-1 (EBAZ4205), default period 5.5 ns
# Reports are written to results/synth/.
# ============================================================================
set part   [expr {[llength $argv] > 0 ? [lindex $argv 0] : "xc7z010clg400-1"}]
set period [expr {[llength $argv] > 1 ? [lindex $argv 1] : 5.5}]
set out    results/synth
file mkdir $out

foreach {top files} {
    conv_systolic   {RTL/systolic_aray/systolic_pe.v RTL/systolic_aray/shift_delay.v RTL/systolic_aray/cnn_systolic.v}
    conv_adder_tree {RTL/adder_tree/cnn_adder_tree.v}
} {
    create_project -in_memory -part $part
    read_verilog $files
    synth_design -top $top -part $part -mode out_of_context
    create_clock -period $period -name i_clk [get_ports i_clk]
    report_utilization     -file $out/${top}_utilization.rpt
    report_timing_summary  -file $out/${top}_timing.rpt
    puts "== $top: DSP48E1 = [llength [get_cells -hier -filter {REF_NAME == DSP48E1}]]"
    close_project
}
