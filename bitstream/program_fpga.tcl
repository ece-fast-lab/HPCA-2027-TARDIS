# Program the VCK190 with the TARDIS device image over JTAG (Vivado hardware manager).
#
#   vivado -mode batch -nolog -nojournal -source bitstream/program_fpga.tcl -tclargs [pdi] [hw_server] [target]
#
#   pdi         device image (default: tardis_vck190_gen4x8.pdi next to this script)
#   hw_server   host:port of the Vivado hw_server that the board's JTAG cable is attached to
#               (default: localhost:3121; start one with "hw_server" on that machine)
#   target      pattern for the JTAG target when the server has several, e.g. */xilinx_tcf/Xilinx/<serial>
#               (default: the only target)
#
# After programming, reboot the host (or rescan the PCIe bus) so that the switch and the devices behind it
# enumerate. The policy registers start at their defaults.

set here       [file dirname [file normalize [info script]]]
set pdi_file   [expr {$argc > 0 ? [lindex $argv 0] : [file join $here tardis_vck190_gen4x8.pdi]}]
set hw_server  [expr {$argc > 1 ? [lindex $argv 1] : "localhost:3121"}]
set target_pat [expr {$argc > 2 ? [lindex $argv 2] : "*"}]
set device_pat "xcvc1902*"
set jtag_freq  15000000

proc bail {msg} {
    puts "ERROR: $msg"
    catch {close_hw_target}
    catch {disconnect_hw_server}
    catch {close_hw_manager}
    exit 1
}

if {![file exists $pdi_file]} { puts "ERROR: device image not found: $pdi_file"; exit 1 }
puts "INFO: device image $pdi_file"
puts "INFO: hw_server    $hw_server"

open_hw_manager
if {[catch {connect_hw_server -url $hw_server -allow_non_jtag} err]} { bail "cannot connect to hw_server $hw_server: $err" }

set targets [get_hw_targets -quiet $target_pat]
if {[llength $targets] == 0} { bail "no JTAG target matches $target_pat" }
if {[llength $targets] > 1} {
    puts "ERROR: several JTAG targets match $target_pat; give one as the third argument:"
    foreach t $targets { puts "  $t" }
    bail "target not unique"
}
current_hw_target $targets
set_property PARAM.FREQUENCY $jtag_freq [current_hw_target]
open_hw_target

set dev [lindex [get_hw_devices -quiet $device_pat] 0]
if {$dev eq ""} { bail "no $device_pat device on target $targets" }
current_hw_device $dev
refresh_hw_device -update_hw_probes false $dev

set_property PROGRAM.FILE $pdi_file $dev
puts "INFO: programming $dev ..."
if {[catch {program_hw_devices $dev} err]} { bail "programming failed: $err" }
refresh_hw_device -update_hw_probes false $dev
puts "INFO: done. Reboot the host or rescan the PCIe bus before using the switch."

catch {close_hw_target}
catch {disconnect_hw_server}
catch {close_hw_manager}
exit 0
