## Zybo Z7-20 (pins the same on the Z7-10), two-board DAQ demo.
## Pins from Digilent's Zybo-Z7-Master.xdc (github.com/Digilent/digilent-xdc, MIT license)

## 125 MHz system clock
set_property -dict { PACKAGE_PIN K17 IOSTANDARD LVCMOS33 } [get_ports sysclk]
create_clock -name sysclk -period 8.000 [get_ports sysclk]

## Buttons: BTN0 = one trigger, BTN1 = trigger train, BTN2/3 spare
set_property -dict { PACKAGE_PIN K18 IOSTANDARD LVCMOS33 } [get_ports {btn[0]}]
set_property -dict { PACKAGE_PIN P16 IOSTANDARD LVCMOS33 } [get_ports {btn[1]}]
set_property -dict { PACKAGE_PIN K19 IOSTANDARD LVCMOS33 } [get_ports {btn[2]}]
set_property -dict { PACKAGE_PIN Y16 IOSTANDARD LVCMOS33 } [get_ports {btn[3]}]

## Switches: SW1..0 = board id (IP 192.168.80.100 + id), SW3 = clock master, SW2 spare
set_property -dict { PACKAGE_PIN G15 IOSTANDARD LVCMOS33 } [get_ports {sw[0]}]
set_property -dict { PACKAGE_PIN P15 IOSTANDARD LVCMOS33 } [get_ports {sw[1]}]
set_property -dict { PACKAGE_PIN W13 IOSTANDARD LVCMOS33 } [get_ports {sw[2]}]
set_property -dict { PACKAGE_PIN T16 IOSTANDARD LVCMOS33 } [get_ports {sw[3]}]

## Pmod JE pin 1: hardware trigger, 3.3 V LVCMOS, rising edge (JE has 200 ohm series resistors)
set_property -dict { PACKAGE_PIN V12 IOSTANDARD LVCMOS33 PULLDOWN TRUE } [get_ports je_trig]

## LEDs: LD0 trigger, LD1 enabled, LD2 drops, LD3 heartbeat
set_property -dict { PACKAGE_PIN M14 IOSTANDARD LVCMOS33 } [get_ports {led[0]}]
set_property -dict { PACKAGE_PIN M15 IOSTANDARD LVCMOS33 } [get_ports {led[1]}]
set_property -dict { PACKAGE_PIN G14 IOSTANDARD LVCMOS33 } [get_ports {led[2]}]
set_property -dict { PACKAGE_PIN D18 IOSTANDARD LVCMOS33 } [get_ports {led[3]}]

## RGB LED LD6: red = MMCM not locked, blue = clock master, green = consumer
set_property -dict { PACKAGE_PIN V16 IOSTANDARD LVCMOS33 } [get_ports led6_r]
set_property -dict { PACKAGE_PIN F17 IOSTANDARD LVCMOS33 } [get_ports led6_g]
set_property -dict { PACKAGE_PIN M17 IOSTANDARD LVCMOS33 } [get_ports led6_b]

## Ethernet PHY reset; must be driven high when Linux uses the network
set_property -dict { PACKAGE_PIN E17 IOSTANDARD LVCMOS33 } [get_ports eth_rst_b]

## HDMI: clock master TX -> consumer RX. Clock = shared clock, d0 = SYNC, d1 = TRIGGER.
## Plain DC levels on the TMDS pairs, no TMDS coding; d2 unused.
set_property -dict { PACKAGE_PIN H16 IOSTANDARD TMDS_33 } [get_ports hdmi_tx_clk_p]
set_property -dict { PACKAGE_PIN H17 IOSTANDARD TMDS_33 } [get_ports hdmi_tx_clk_n]
set_property -dict { PACKAGE_PIN D19 IOSTANDARD TMDS_33 } [get_ports {hdmi_tx_p[0]}]
set_property -dict { PACKAGE_PIN D20 IOSTANDARD TMDS_33 } [get_ports {hdmi_tx_n[0]}]
set_property -dict { PACKAGE_PIN C20 IOSTANDARD TMDS_33 } [get_ports {hdmi_tx_p[1]}]
set_property -dict { PACKAGE_PIN B20 IOSTANDARD TMDS_33 } [get_ports {hdmi_tx_n[1]}]
set_property -dict { PACKAGE_PIN E18 IOSTANDARD LVCMOS33 } [get_ports hdmi_tx_hpd]

set_property -dict { PACKAGE_PIN U18 IOSTANDARD TMDS_33 } [get_ports hdmi_rx_clk_p]
set_property -dict { PACKAGE_PIN U19 IOSTANDARD TMDS_33 } [get_ports hdmi_rx_clk_n]
set_property -dict { PACKAGE_PIN V20 IOSTANDARD TMDS_33 } [get_ports {hdmi_rx_p[0]}]
set_property -dict { PACKAGE_PIN W20 IOSTANDARD TMDS_33 } [get_ports {hdmi_rx_n[0]}]
set_property -dict { PACKAGE_PIN T20 IOSTANDARD TMDS_33 } [get_ports {hdmi_rx_p[1]}]
set_property -dict { PACKAGE_PIN U20 IOSTANDARD TMDS_33 } [get_ports {hdmi_rx_n[1]}]
set_property -dict { PACKAGE_PIN W19 IOSTANDARD LVCMOS33 } [get_ports hdmi_rx_hpd]

create_clock -name hdmi_rx_clk -period 8.000 [get_ports hdmi_rx_clk_p]
## the MMCM runs from one input or the other, never both
set_clock_groups -physically_exclusive \
    -group [get_clocks -include_generated_clocks sysclk] \
    -group [get_clocks -include_generated_clocks hdmi_rx_clk]
## SYNC / TRIGGER are sampled at an unknown phase (synchronizer inside), the TX side
## leaves through ODDRs
set_false_path -from [get_ports {hdmi_rx_p[*] hdmi_rx_n[*] hdmi_tx_hpd}]
set_false_path -to   [get_ports {hdmi_tx_clk_* hdmi_tx_p[*] hdmi_tx_n[*] hdmi_rx_hpd}]

## Buttons, switches and LEDs are asynchronous to everything (synchronized inside)
set_false_path -from [get_ports {btn[*] sw[*] je_trig}]
set_false_path -to   [get_ports {led[*] led6_* eth_rst_b}]
