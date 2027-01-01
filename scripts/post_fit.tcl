# Run by quartus_sta -t on a fitted project: post_fit.tcl <revision> <out file>
# Writes, for post_fit.py:
#   SDC <count> registers|clocks <pattern>     every pattern of NWS3860.sdc
#   SLACK <corner> <analysis> <slack> <clock>  worst slack, every corner
#   ENTITY <setup slack> <registers> <entity>  worst slack into each entity
#   RAMREG, RAMIN, RAMEN, RAMOUT               every corner, see ram_ports.tcl
#   READ <slack> <allowed ns> <from> -> <to>   worst path of a register file read, into e_rs_v and e_rt_v
#   PATH <slack> <from> -> <to>                the worst setup paths
#   CDC, CROSS                                 see crossings.tcl
#   CORE <clocks> <slack> <from> -> <to>       the worst of the core clock by clocks allowed, 15 of each, one a cone
package require ::quartus::project
package require ::quartus::sta
foreach {rev out} $quartus(args) break
source ram_ports.tcl
source crossings.tcl

project_open $rev -revision $rev
create_timing_netlist
read_sdc
update_timing_netlist
set f [open $out w]

# The braced lists after get_registers and get_clocks, without the comments.
set fd [open $rev.sdc]; set text [read $fd]; close $fd
regsub -all -line {^\s*#.*$} $text {} text
set text [string map [list "\\\n" " "] $text]
foreach {all kind list} [regexp -all -inline {get_(registers|clocks)\s+(?:-nowarn\s+)?\{([^\}]*)\}} $text] {
	foreach pat [regexp -all -inline {\S+} $list] {
		set n 0
		catch {set n [get_collection_size [get_$kind -nowarn $pat]]}
		puts $f "SDC $n $kind $pat"
	}
}

# Number of registers under each entity down to the devices of n38_core.
array set count {}
foreach_in_collection r [get_registers *] {
	set part [split [get_register_info -name $r] |]
	set depth [llength $part]
	for {set i 1} {$i < $depth && $i <= 5} {incr i} {
		set name [join [lrange $part 0 [expr {$i - 1}]] |]
		if {[string match "emu:emu*" $name] || $i == 1} {
			if {![info exists count($name)]} {set count($name) 0}
			incr count($name)
		}
	}
}
foreach name [lsort [array names count]] {
	set slack none
	set pat "[string map {\[ ? \] ?} $name]|*"
	foreach_in_collection p [get_timing_paths -setup -npaths 1 -to [get_registers -nowarn $pat]] {
		set slack [get_path_info -slack $p]
	}
	puts $f "ENTITY $slack $count($name) $name"
}
foreach reg {e_rs_v e_rt_v} {
	foreach_in_collection p [get_timing_paths -setup -npaths 1 -to [get_registers -nowarn "*|r3000_cpu:u_cpu|$reg*"]] {
		puts $f "READ [get_path_info -slack $p] [format %.1f [expr {[get_path_info -latch_time $p] - [get_path_info -launch_time $p]}]] [get_node_info -name [get_path_info -from $p]] -> [get_node_info -name [get_path_info -to $p]]"
	}
}
foreach_in_collection p [get_timing_paths -setup -npaths 40] {
	puts $f "PATH [get_path_info -slack $p] [get_node_info -name [get_path_info -from $p]] -> [get_node_info -name [get_path_info -to $p]]"
}
# The paths of two and of four clocks are far behind those of one, so the R3000
# is also asked for alone, and the 68030 with both ends inside: every register
# of it, as its paths of one clock come before all those of four.
array set core {}
foreach {n from to} {4000 * * 4000 * *|r3000_r3010:u_r3000|* 20000 *|ap030_top:u_cpu|* *|ap030_top:u_cpu|*} {
	catch {
		set clk [get_clocks {*|pll|pll_inst|altera_pll_i|*divclk}]
		set period [get_clock_info -period $clk]
		foreach_in_collection p [get_timing_paths -setup -npaths $n -nworst 1 -from_clock $clk -to_clock $clk -from [get_registers -nowarn $from] -to [get_registers -nowarn $to]] {
			set k [expr {round(([get_path_info -latch_time $p] - [get_path_info -launch_time $p]) / $period)}]
			set core([get_node_info -name [get_path_info -from $p]]\ ->\ [get_node_info -name [get_path_info -to $p]]) [list $k [get_path_info -slack $p]]
		}
	}
}
set rows {}
foreach {name v} [array get core] {lappend rows [list $name [lindex $v 1] [lindex $v 0]]}
array set shown {}
foreach x [lsort -real -index 1 $rows] {
	foreach {name slack k} $x break
	regsub -all {\d+} $name # cone
	if {[info exists seen($k,$cone)]} continue
	set seen($k,$cone) 1
	if {[incr shown($k)] <= 15} {puts $f "CORE $k $slack $name"}
}

foreach_in_collection oc [get_available_operating_conditions] {
	set_operating_conditions $oc
	update_timing_netlist
	ram_ports $f
	foreach a {setup hold recovery removal mpw} {
		foreach d [get_clock_domain_info -$a] {
			puts $f "SLACK [get_operating_conditions_info $oc -name] $a [lindex $d 1] [lindex $d 0]"
		}
	}
}
crossings $f {*|pll|pll_inst|altera_pll_i|*[0].*|divclk} {*|pll_pix|altera_pll_i|*divclk}
puts $f "END"
close $f
delete_timing_netlist
project_close
