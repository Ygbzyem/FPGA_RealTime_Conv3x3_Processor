####################################################
## EBAZ4205 (XC7Z010-CLG400-1) board constraints
## Used by scripts/vivado/build_ebaz4205.tcl
## The PL clock (FCLK_CLK0 = 100 MHz) comes from the PS and is constrained
## automatically by the processing_system7 IP, so no create_clock is needed.
## Pin numbers follow the community EBAZ4205 references
## (KeitetsuWorks/EBAZ4205, xjtuecho/EBAZ4205).
####################################################

## 25 MHz clock for the IP101GA Ethernet PHY (only needed on boards without
## the Y3 crystal; harmless otherwise)
set_property -dict {PACKAGE_PIN U18 IOSTANDARD LVCMOS33} [get_ports FCLK_CLK3_0]

## Ethernet ENET0 (MII through EMIO)
set_property -dict {PACKAGE_PIN U14 IOSTANDARD LVCMOS33} [get_ports ENET0_GMII_RX_CLK_0]
set_property -dict {PACKAGE_PIN U15 IOSTANDARD LVCMOS33} [get_ports ENET0_GMII_TX_CLK_0]
set_property -dict {PACKAGE_PIN W16 IOSTANDARD LVCMOS33} [get_ports ENET0_GMII_RX_DV_0]
set_property -dict {PACKAGE_PIN W19 IOSTANDARD LVCMOS33} [get_ports {ENET0_GMII_TX_EN_0[0]}]
set_property -dict {PACKAGE_PIN Y16 IOSTANDARD LVCMOS33} [get_ports {enet0_gmii_rxd[0]}]
set_property -dict {PACKAGE_PIN V16 IOSTANDARD LVCMOS33} [get_ports {enet0_gmii_rxd[1]}]
set_property -dict {PACKAGE_PIN V17 IOSTANDARD LVCMOS33} [get_ports {enet0_gmii_rxd[2]}]
set_property -dict {PACKAGE_PIN Y17 IOSTANDARD LVCMOS33} [get_ports {enet0_gmii_rxd[3]}]
set_property -dict {PACKAGE_PIN W18 IOSTANDARD LVCMOS33} [get_ports {enet0_gmii_txd[0]}]
set_property -dict {PACKAGE_PIN Y18 IOSTANDARD LVCMOS33} [get_ports {enet0_gmii_txd[1]}]
set_property -dict {PACKAGE_PIN V18 IOSTANDARD LVCMOS33} [get_ports {enet0_gmii_txd[2]}]
set_property -dict {PACKAGE_PIN Y19 IOSTANDARD LVCMOS33} [get_ports {enet0_gmii_txd[3]}]
set_property -dict {PACKAGE_PIN W15 IOSTANDARD LVCMOS33} [get_ports MDIO_ETHERNET_0_0_mdc]
set_property -dict {PACKAGE_PIN Y14 IOSTANDARD LVCMOS33} [get_ports MDIO_ETHERNET_0_0_mdio_io]

## 25 MHz MII clocks from the PHY
create_clock -period 40.000 -name enet0_rx_clk [get_ports ENET0_GMII_RX_CLK_0]
create_clock -period 40.000 -name enet0_tx_clk [get_ports ENET0_GMII_TX_CLK_0]

## On-board LEDs (EMIO GPIO 0/1): LED[0] red, LED[1] green
set_property -dict {PACKAGE_PIN W14 IOSTANDARD LVCMOS33} [get_ports {LED[0]}]
set_property -dict {PACKAGE_PIN W13 IOSTANDARD LVCMOS33} [get_ports {LED[1]}]

## ---------------------------------------------------------------------------
## ILI9341 2.8" SPI LCD + XPT2046 touch on header DATA1 (2x10, 2.0 mm pitch)
## Bank 35 = 3.3 V. Header pin 3 = GND. Pins 1-2 = VCC-DATA (board input
## 5-12 V): never power the LCD from them; feed module VCC from an external
## 5 V supply (common GND). LCD SDO and the SD_* pins are left unconnected.
## Pin numbers: xjtuecho/EBAZ4205 Development/EBAZ4205.xdc
## ---------------------------------------------------------------------------
##                                                            header   LCD pin
set_property -dict {PACKAGE_PIN A20 IOSTANDARD LVCMOS33 SLEW FAST DRIVE 8} [get_ports lcd_sck]    ;# DATA1-5  SCK
set_property -dict {PACKAGE_PIN H16 IOSTANDARD LVCMOS33 SLEW FAST DRIVE 8} [get_ports lcd_mosi]   ;# DATA1-6  SDI(MOSI)
set_property -dict {PACKAGE_PIN B19 IOSTANDARD LVCMOS33} [get_ports lcd_dc]                       ;# DATA1-7  DC/RS
set_property -dict {PACKAGE_PIN B20 IOSTANDARD LVCMOS33} [get_ports lcd_cs_n]                     ;# DATA1-8  CS
set_property -dict {PACKAGE_PIN C20 IOSTANDARD LVCMOS33} [get_ports lcd_rst_n]                    ;# DATA1-9  RESET
set_property -dict {PACKAGE_PIN H17 IOSTANDARD LVCMOS33} [get_ports lcd_bl]                       ;# DATA1-11 LED
set_property -dict {PACKAGE_PIN D20 IOSTANDARD LVCMOS33} [get_ports touch_sclk]                   ;# DATA1-13 T_CLK
set_property -dict {PACKAGE_PIN D18 IOSTANDARD LVCMOS33} [get_ports touch_cs_n]                   ;# DATA1-14 T_CS
set_property -dict {PACKAGE_PIN H18 IOSTANDARD LVCMOS33} [get_ports touch_mosi]                   ;# DATA1-15 T_DIN
set_property -dict {PACKAGE_PIN D19 IOSTANDARD LVCMOS33 PULLUP true} [get_ports touch_miso]       ;# DATA1-16 T_DO
set_property -dict {PACKAGE_PIN F20 IOSTANDARD LVCMOS33 PULLUP true} [get_ports touch_irq_n]      ;# DATA1-17 T_IRQ

## SCK is generated from FCLK0 by the controller itself and MOSI/DC change
## half an SCK period before the panel samples them, so the pins need no
## input/output delay constraint (<= 50 MHz SCK, 10 ns between edges).
set_false_path -to   [get_ports {lcd_* touch_sclk touch_mosi touch_cs_n}]
set_false_path -from [get_ports {touch_miso touch_irq_n}]
