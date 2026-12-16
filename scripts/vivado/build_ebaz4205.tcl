# ============================================================================
# build_ebaz4205.tcl
# ----------------------------------------------------------------------------
# Creates the Vivado project for the EBAZ4205 board, builds the block design
#   Zynq PS7 + AXI DMA (MM2S/S2MM, simple mode) + conv3x3_axis_top
#   + ILI9488 3.5" LCD: AXI DMA (MM2S only) + ili9488_spi_ctrl, touch on PS SPI1
# runs synthesis / implementation / bitstream and exports the XSA for Vitis.
#
# Usage (from the repository root, Vivado 2021.2 or newer):
#   vivado -mode batch -source scripts/vivado/build_ebaz4205.tcl
#   vivado -mode batch -source scripts/vivado/build_ebaz4205.tcl -tclargs adder_tree
#   vivado -mode batch -source scripts/vivado/build_ebaz4205.tcl -tclargs systolic_aray bd_only
#
# Arguments:
#   argv[0] : convolution core folder under RTL/ (systolic_aray | adder_tree)
#   argv[1] : "bd_only" = stop after creating the block design (open the GUI)
#
# Outputs:
#   build/ebaz4205/                       Vivado project (not committed)
#   build/ebaz4205/conv3x3_ebaz4205.xsa   hardware platform for Vitis
#   results/ebaz4205/<core>/*.rpt         utilization and timing reports
#
# Address map (M_AXI_GP0):
#   0x4040_0000  axi_dma_0   (AXI DMA register space, 64 KB)
#   0x4041_0000  axi_dma_lcd (AXI DMA for the LCD pixel stream, 64 KB)
#   0x43C0_0000  conv3x3_0   (conv3x3 AXI-Lite register file, 64 KB)
#   0x43C1_0000  lcd_0       (ili9488_spi_ctrl AXI-Lite register file, 64 KB)
# Interrupts (IRQ_F2P): [0] DMA MM2S = ID 61, [1] DMA S2MM = ID 62, [2] conv3x3 done = ID 63,
#                       [3] LCD DMA MM2S = ID 64
# LCD pins (header DATA1) and touch SPI (PS SPI1 over EMIO): see constraint/ebaz4205.xdc
# ============================================================================

set script_dir [file dirname [file normalize [info script]]]
set repo_dir   [file normalize "$script_dir/../.."]

set core_arch "systolic_aray"
set bd_only   0
if {$argc >= 1} { set core_arch [lindex $argv 0] }
if {$argc >= 2 && [lindex $argv 1] eq "bd_only"} { set bd_only 1 }

set proj_name "ebaz4205"
set proj_dir  "$repo_dir/build/$proj_name"
set part      "xc7z010clg400-1"
set bd_name   "conv3x3_system"
set rpt_dir   "$repo_dir/results/ebaz4205/$core_arch"

puts "INFO: conv3x3 core = RTL/$core_arch, part = $part"

# ----------------------------------------------------------------------------
# Project and sources
# ----------------------------------------------------------------------------
create_project $proj_name $proj_dir -part $part -force
set_property target_language Verilog [current_project]

# One convolution architecture per build (both define module top_module)
set rtl_files [concat \
    [glob -nocomplain $repo_dir/RTL/common/*.v] \
    [glob -nocomplain $repo_dir/RTL/$core_arch/*.v] \
    [glob -nocomplain $repo_dir/RTL/axi_wrapper/*.v] \
    [glob -nocomplain $repo_dir/RTL/lcd/*.v] ]
add_files -norecurse -fileset sources_1 $rtl_files
add_files -norecurse -fileset constrs_1 $repo_dir/constraint/ebaz4205.xdc
update_compile_order -fileset sources_1

# ----------------------------------------------------------------------------
# Block design
# ----------------------------------------------------------------------------
create_bd_design $bd_name

proc vlnv_of {name} {
    # newest installed version of a Xilinx IP, e.g. vlnv_of axi_dma
    # -> xilinx.com:ip:axi_dma:7.1. The ipdef NAME property is the full VLNV,
    # so match the VLNV pattern instead of filtering on NAME.
    set defs [get_ipdefs -all -quiet "xilinx.com:ip:${name}:*"]
    if {[llength $defs] == 0} {
        update_ip_catalog
        set defs [get_ipdefs -all -quiet "xilinx.com:ip:${name}:*"]
    }
    if {[llength $defs] == 0} {
        error "IP xilinx.com:ip:${name} not found in the Vivado IP catalog"
    }
    return [lindex [lsort -dictionary $defs] end]
}

# --- Zynq PS7 -----------------------------------------------------------------
source $script_dir/ebaz4205_ps7_preset.tcl
set ps7 [create_bd_cell -type ip -vlnv [vlnv_of processing_system7] ps7]
set_property -dict $EBAZ4205_PS7_PRESET $ps7
set_property -dict [list \
    CONFIG.PCW_FPGA0_PERIPHERAL_FREQMHZ {100} \
    CONFIG.PCW_USE_M_AXI_GP0 {1} \
    CONFIG.PCW_USE_S_AXI_HP0 {1} \
    CONFIG.PCW_S_AXI_HP0_DATA_WIDTH {64} \
    CONFIG.PCW_USE_FABRIC_INTERRUPT {1} \
    CONFIG.PCW_IRQ_F2P_INTR {1} \
    CONFIG.PCW_SPI1_PERIPHERAL_ENABLE {1} \
    CONFIG.PCW_SPI1_SPI1_IO {EMIO} \
] $ps7

apply_bd_automation -rule xilinx.com:bd_rule:processing_system7 \
    -config {make_external "FIXED_IO, DDR" apply_board_preset "0" Master "Disable" Slave "Disable"} $ps7

# --- Ethernet PHY (MII over EMIO) and LEDs ----------------------------------------
# explicit port name (make_bd_intf_pins_external picks _0 or _1 depending on
# the Vivado version, and constraint/ebaz4205.xdc expects MDIO_ETHERNET_0_0)
create_bd_intf_port -mode Master -vlnv xilinx.com:interface:mdio_rtl:1.0 MDIO_ETHERNET_0_0
connect_bd_intf_net [get_bd_intf_pins ps7/MDIO_ETHERNET_0] [get_bd_intf_ports MDIO_ETHERNET_0_0]

create_bd_port -dir I -type clk -freq_hz 25000000 ENET0_GMII_RX_CLK_0
create_bd_port -dir I -type clk -freq_hz 25000000 ENET0_GMII_TX_CLK_0
create_bd_port -dir I ENET0_GMII_RX_DV_0
create_bd_port -dir O -from 0 -to 0 ENET0_GMII_TX_EN_0
create_bd_port -dir I -from 3 -to 0 enet0_gmii_rxd
create_bd_port -dir O -from 3 -to 0 enet0_gmii_txd
create_bd_port -dir O -type clk FCLK_CLK3_0
create_bd_port -dir O -from 1 -to 0 LED

connect_bd_net [get_bd_ports ENET0_GMII_RX_CLK_0] [get_bd_pins ps7/ENET0_GMII_RX_CLK]
connect_bd_net [get_bd_ports ENET0_GMII_TX_CLK_0] [get_bd_pins ps7/ENET0_GMII_TX_CLK]
connect_bd_net [get_bd_ports ENET0_GMII_RX_DV_0]  [get_bd_pins ps7/ENET0_GMII_RX_DV]
connect_bd_net [get_bd_ports ENET0_GMII_TX_EN_0]  [get_bd_pins ps7/ENET0_GMII_TX_EN]
connect_bd_net [get_bd_ports FCLK_CLK3_0]         [get_bd_pins ps7/FCLK_CLK3]

# PS MAC is GMII (8 bit), the PHY is MII (4 bit): pad RXD, slice TXD
set rxd_cat [create_bd_cell -type ip -vlnv [vlnv_of xlconcat] enet_rxd_concat]
set_property -dict [list CONFIG.NUM_PORTS {2} CONFIG.IN0_WIDTH {4} CONFIG.IN1_WIDTH {4}] $rxd_cat
connect_bd_net [get_bd_ports enet0_gmii_rxd] [get_bd_pins enet_rxd_concat/In0]
connect_bd_net [get_bd_pins enet_rxd_concat/dout] [get_bd_pins ps7/ENET0_GMII_RXD]

set txd_slc [create_bd_cell -type ip -vlnv [vlnv_of xlslice] enet_txd_slice]
set_property -dict [list CONFIG.DIN_WIDTH {8} CONFIG.DIN_FROM {3} CONFIG.DIN_TO {0} CONFIG.DOUT_WIDTH {4}] $txd_slc
connect_bd_net [get_bd_pins ps7/ENET0_GMII_TXD] [get_bd_pins enet_txd_slice/Din]
connect_bd_net [get_bd_pins enet_txd_slice/Dout] [get_bd_ports enet0_gmii_txd]

set led_slc [create_bd_cell -type ip -vlnv [vlnv_of xlslice] led_slice]
set_property -dict [list CONFIG.DIN_WIDTH {64} CONFIG.DIN_FROM {1} CONFIG.DIN_TO {0} CONFIG.DOUT_WIDTH {2}] $led_slc
connect_bd_net [get_bd_pins ps7/GPIO_O] [get_bd_pins led_slice/Din]
connect_bd_net [get_bd_pins led_slice/Dout] [get_bd_ports LED]

# --- AXI DMA (simple register mode, 8-bit streams) ----------------------------
set dma [create_bd_cell -type ip -vlnv [vlnv_of axi_dma] axi_dma_0]
set_property -dict [list \
    CONFIG.c_include_sg {0} \
    CONFIG.c_sg_length_width {23} \
    CONFIG.c_m_axi_mm2s_data_width {32} \
    CONFIG.c_m_axis_mm2s_tdata_width {8} \
    CONFIG.c_m_axi_s2mm_data_width {32} \
    CONFIG.c_s_axis_s2mm_tdata_width {8} \
    CONFIG.c_mm2s_burst_size {16} \
    CONFIG.c_s2mm_burst_size {16} \
] $dma

# --- conv3x3 accelerator (RTL module reference) ---------------------------------
set conv [create_bd_cell -type module -reference conv3x3_axis_top conv3x3_0]

connect_bd_intf_net [get_bd_intf_pins axi_dma_0/M_AXIS_MM2S] [get_bd_intf_pins conv3x3_0/s_axis]
connect_bd_intf_net [get_bd_intf_pins conv3x3_0/m_axis]      [get_bd_intf_pins axi_dma_0/S_AXIS_S2MM]

# --- ILI9488 LCD: second AXI DMA (MM2S only) + SPI controller ----------------
set dma_lcd [create_bd_cell -type ip -vlnv [vlnv_of axi_dma] axi_dma_lcd]
set_property -dict [list \
    CONFIG.c_include_sg {0} \
    CONFIG.c_sg_length_width {23} \
    CONFIG.c_include_s2mm {0} \
    CONFIG.c_m_axi_mm2s_data_width {32} \
    CONFIG.c_m_axis_mm2s_tdata_width {8} \
    CONFIG.c_mm2s_burst_size {16} \
] $dma_lcd

set lcd [create_bd_cell -type module -reference ili9488_spi_ctrl lcd_0]
connect_bd_intf_net [get_bd_intf_pins axi_dma_lcd/M_AXIS_MM2S] [get_bd_intf_pins lcd_0/s_axis]

foreach {port pin} {lcd_sck o_lcd_sck lcd_mosi o_lcd_mosi lcd_dc o_lcd_dc \
                    lcd_cs_n o_lcd_cs_n lcd_rst_n o_lcd_rst_n lcd_bl o_lcd_bl} {
    create_bd_port -dir O $port
    connect_bd_net [get_bd_ports $port] [get_bd_pins lcd_0/$pin]
}
create_bd_port -dir I touch_irq_n
connect_bd_net [get_bd_ports touch_irq_n] [get_bd_pins lcd_0/i_touch_irq_n]

# --- XPT2046 touch controller on PS SPI1 (EMIO) --------------------------------
foreach {port pin dir} {touch_sclk SPI1_SCLK_O O touch_mosi SPI1_MOSI_O O \
                        touch_cs_n SPI1_SS_O O touch_miso SPI1_MISO_I I} {
    create_bd_port -dir $dir $port
    connect_bd_net [get_bd_ports $port] [get_bd_pins ps7/$pin]
}
# master mode: SS_I must be high (low = "another master", the controller
# stops with a mode fault); SCLK_I / MOSI_I are only used in slave mode
set spi_one [create_bd_cell -type ip -vlnv [vlnv_of xlconstant] spi1_ss_in_high]
set_property -dict [list CONFIG.CONST_WIDTH {1} CONFIG.CONST_VAL {1}] $spi_one
connect_bd_net [get_bd_pins spi1_ss_in_high/dout] [get_bd_pins ps7/SPI1_SS_I]
set spi_zero [create_bd_cell -type ip -vlnv [vlnv_of xlconstant] spi1_in_low]
set_property -dict [list CONFIG.CONST_WIDTH {1} CONFIG.CONST_VAL {0}] $spi_zero
connect_bd_net [get_bd_pins spi1_in_low/dout] [get_bd_pins ps7/SPI1_SCLK_I] [get_bd_pins ps7/SPI1_MOSI_I]

# --- AXI connections (clock/reset added by the automation) --------------------
apply_bd_automation -rule xilinx.com:bd_rule:axi4 -config { \
    Clk_master {/ps7/FCLK_CLK0 (100 MHz)} Clk_slave {Auto} Clk_xbar {Auto} \
    Master {/ps7/M_AXI_GP0} Slave {/axi_dma_0/S_AXI_LITE} \
    ddr_seg {Auto} intc_ip {New AXI Interconnect} master_apm {0}} \
    [get_bd_intf_pins axi_dma_0/S_AXI_LITE]
apply_bd_automation -rule xilinx.com:bd_rule:axi4 -config { \
    Clk_master {/ps7/FCLK_CLK0 (100 MHz)} Clk_slave {Auto} Clk_xbar {Auto} \
    Master {/ps7/M_AXI_GP0} Slave {/conv3x3_0/s_axi} \
    ddr_seg {Auto} intc_ip {Auto} master_apm {0}} \
    [get_bd_intf_pins conv3x3_0/s_axi]
apply_bd_automation -rule xilinx.com:bd_rule:axi4 -config { \
    Clk_master {/ps7/FCLK_CLK0 (100 MHz)} Clk_slave {Auto} Clk_xbar {Auto} \
    Master {/axi_dma_0/M_AXI_MM2S} Slave {/ps7/S_AXI_HP0} \
    ddr_seg {Auto} intc_ip {New AXI SmartConnect} master_apm {0}} \
    [get_bd_intf_pins ps7/S_AXI_HP0]
apply_bd_automation -rule xilinx.com:bd_rule:axi4 -config { \
    Clk_master {/ps7/FCLK_CLK0 (100 MHz)} Clk_slave {Auto} Clk_xbar {Auto} \
    Master {/axi_dma_0/M_AXI_S2MM} Slave {/ps7/S_AXI_HP0} \
    ddr_seg {Auto} intc_ip {Auto} master_apm {0}} \
    [get_bd_intf_pins axi_dma_0/M_AXI_S2MM]
apply_bd_automation -rule xilinx.com:bd_rule:axi4 -config { \
    Clk_master {/ps7/FCLK_CLK0 (100 MHz)} Clk_slave {Auto} Clk_xbar {Auto} \
    Master {/ps7/M_AXI_GP0} Slave {/axi_dma_lcd/S_AXI_LITE} \
    ddr_seg {Auto} intc_ip {Auto} master_apm {0}} \
    [get_bd_intf_pins axi_dma_lcd/S_AXI_LITE]
apply_bd_automation -rule xilinx.com:bd_rule:axi4 -config { \
    Clk_master {/ps7/FCLK_CLK0 (100 MHz)} Clk_slave {Auto} Clk_xbar {Auto} \
    Master {/ps7/M_AXI_GP0} Slave {/lcd_0/s_axi} \
    ddr_seg {Auto} intc_ip {Auto} master_apm {0}} \
    [get_bd_intf_pins lcd_0/s_axi]
apply_bd_automation -rule xilinx.com:bd_rule:axi4 -config { \
    Clk_master {/ps7/FCLK_CLK0 (100 MHz)} Clk_slave {Auto} Clk_xbar {Auto} \
    Master {/axi_dma_lcd/M_AXI_MM2S} Slave {/ps7/S_AXI_HP0} \
    ddr_seg {Auto} intc_ip {Auto} master_apm {0}} \
    [get_bd_intf_pins axi_dma_lcd/M_AXI_MM2S]

# make sure every clock / reset of the datapath is on FCLK0 domain
foreach pin {conv3x3_0/aclk axi_dma_0/m_axi_mm2s_aclk axi_dma_0/m_axi_s2mm_aclk axi_dma_0/s_axi_lite_aclk \
             lcd_0/aclk axi_dma_lcd/m_axi_mm2s_aclk axi_dma_lcd/s_axi_lite_aclk} {
    if {[llength [get_bd_nets -quiet -of_objects [get_bd_pins $pin]]] == 0} {
        connect_bd_net [get_bd_pins ps7/FCLK_CLK0] [get_bd_pins $pin]
    }
}
set rst_cell [lindex [get_bd_cells -filter {VLNV =~ "*proc_sys_reset*"}] 0]
foreach pin {conv3x3_0/aresetn lcd_0/aresetn} {
    if {[llength [get_bd_nets -quiet -of_objects [get_bd_pins $pin]]] == 0} {
        connect_bd_net [get_bd_pins $rst_cell/peripheral_aresetn] [get_bd_pins $pin]
    }
}

# --- Interrupts ---------------------------------------------------------------
set irq_cat [create_bd_cell -type ip -vlnv [vlnv_of xlconcat] irq_concat]
set_property -dict [list CONFIG.NUM_PORTS {4}] $irq_cat
connect_bd_net [get_bd_pins axi_dma_0/mm2s_introut] [get_bd_pins irq_concat/In0]
connect_bd_net [get_bd_pins axi_dma_0/s2mm_introut] [get_bd_pins irq_concat/In1]
connect_bd_net [get_bd_pins conv3x3_0/o_irq]        [get_bd_pins irq_concat/In2]
connect_bd_net [get_bd_pins axi_dma_lcd/mm2s_introut] [get_bd_pins irq_concat/In3]
connect_bd_net [get_bd_pins irq_concat/dout]        [get_bd_pins ps7/IRQ_F2P]

# --- Address map ----------------------------------------------------------------
assign_bd_address
set dma_seg  [get_bd_addr_segs -of_objects [get_bd_addr_spaces ps7/Data] -filter {NAME =~ "*axi_dma_0*"}]
set dlcd_seg [get_bd_addr_segs -of_objects [get_bd_addr_spaces ps7/Data] -filter {NAME =~ "*axi_dma_lcd*"}]
set_property offset 0x40410000 $dlcd_seg
set_property range  64K        $dlcd_seg
set lcd_seg  [get_bd_addr_segs -of_objects [get_bd_addr_spaces ps7/Data] -filter {NAME =~ "*lcd_0*"}]
set_property offset 0x43C10000 $lcd_seg
set_property range  64K        $lcd_seg
set_property offset 0x40400000 $dma_seg
set_property range  64K        $dma_seg
set conv_seg [get_bd_addr_segs -of_objects [get_bd_addr_spaces ps7/Data] -filter {NAME =~ "*conv3x3_0*"}]
set_property offset 0x43C00000 $conv_seg
set_property range  64K        $conv_seg

regenerate_bd_layout
validate_bd_design
save_bd_design

set bd_file [get_files $bd_name.bd]
make_wrapper -files $bd_file -top
add_files -norecurse [file normalize "$proj_dir/$proj_name.gen/sources_1/bd/$bd_name/hdl/${bd_name}_wrapper.v"]
set_property top ${bd_name}_wrapper [current_fileset]
update_compile_order -fileset sources_1

if {$bd_only} {
    puts "INFO: block design created, stopping (bd_only). Open $proj_dir/$proj_name.xpr"
    return
}

# ----------------------------------------------------------------------------
# Build
# ----------------------------------------------------------------------------
launch_runs synth_1 -jobs 4
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] ne "100%"} { error "synthesis failed" }

launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} { error "implementation failed" }

open_run impl_1
file mkdir $rpt_dir
report_utilization    -file $rpt_dir/utilization_impl.rpt
report_utilization    -hierarchical -file $rpt_dir/utilization_hier_impl.rpt
report_timing_summary -file $rpt_dir/timing_summary_impl.rpt

write_hw_platform -fixed -include_bit -force $proj_dir/conv3x3_ebaz4205.xsa

set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
puts "INFO: done. WNS = $wns ns @ 100 MHz FCLK0. XSA: $proj_dir/conv3x3_ebaz4205.xsa"
