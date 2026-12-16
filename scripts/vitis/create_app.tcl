# ============================================================================
# create_app.tcl  (XSCT, Vitis Classic 2021.2 - 2023.2)
# ----------------------------------------------------------------------------
# Builds the bare-metal application for the EBAZ4205 board from the XSA
# exported by scripts/vivado/build_ebaz4205.tcl:
#   platform (standalone + lwIP)  ->  "lwIP Echo Server" template
#   -> echo.c replaced by sw/ebaz4205_app/src/{conv_server.c, conv3x3_hw.c/.h}
#
# Usage (from the repository root):
#   xsct scripts/vitis/create_app.tcl
# Output: build/vitis/conv3x3_server/Debug/conv3x3_server.elf
# ============================================================================
set script_dir [file dirname [file normalize [info script]]]
set repo_dir   [file normalize "$script_dir/../.."]
set xsa        "$repo_dir/build/ebaz4205/conv3x3_ebaz4205.xsa"
set ws         "$repo_dir/build/vitis"
set lwip_lib   "lwip211"     ;# lwip211 for 2021.x/2022.1, lwip213 for 2022.2+

if {![file exists $xsa]} { error "XSA not found: $xsa (run the Vivado build first)" }

setws $ws
platform create -name ebaz4205_pf -hw $xsa -proc ps7_cortexa9_0 -os standalone -out $ws
platform active ebaz4205_pf
domain active standalone_domain
bsp setlib -name $lwip_lib
# EBAZ4205 uses an IP101GA 10/100 PHY: force 100 Mbps instead of autodetect
bsp config phy_link_speed CONFIG_LINKSPEED100
bsp config lwip_dhcp false
platform generate

app create -name conv3x3_server -platform ebaz4205_pf -domain standalone_domain \
    -template {lwIP Echo Server} -lang c
file delete -force $ws/conv3x3_server/src/echo.c
importsources -name conv3x3_server -path $repo_dir/sw/ebaz4205_app/src
app build -name conv3x3_server
puts "INFO: ELF = $ws/conv3x3_server/Debug/conv3x3_server.elf"
