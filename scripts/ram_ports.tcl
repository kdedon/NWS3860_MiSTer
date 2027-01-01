# ram_ports <file>: the timing of the RAM blocks in the groups of NWS3860.sdc.
#   RAMREG <group> <ports> <ports with a path>   registers in RAM ports
#   RAMIN <slack> <ns> <ports> <RAM> <function> <port>
#       worst setup path into the ports of that name from the group and from
#       pr_*, and the time it is allowed: one clock, or more if excepted
#   RAMEN <slack> <ns> <pins> <group> <from>     worst path into their clock enables, from anywhere
#   RAMOUT <slack> <ns> <RAM> <to>               worst path from it into the group
proc ram_ports {f} {
	foreach group {r3000_r3010:u_r3000 ap030_top:u_cpu kmin_scc:u_scc} {
		set regs [get_registers -nowarn "*|$group|*"]
		if {[get_collection_size $regs] == 0} continue
		set rams [get_registers -nowarn "*|$group|*altsyncram:*|*ram_block* *|$group|*altdpram:*|*lutrama*"]
		set from [get_registers -nowarn "*|$group|* *|r3000_bus_ce:u_bce|pr_*"]
		set re {^(.*\|alt(?:syncram|dpram):[^|]+)\|([^|:]+):[^|]*\|[^~]*~(.*?)_?\d*$}
		set ends 0
		array unset n; array unset worst; array unset out
		if {[get_collection_size $rams] > 0} {
			foreach_in_collection p [get_timing_paths -setup -nworst 1 -npaths 100000 -from $from -to $rams] {
				incr ends
				set name [get_node_info -name [get_path_info -to $p]]
				if {![regexp $re $name -> ram func port]} {set ram $name; set func ?; set port ?}
				set ns [expr {[get_path_info -latch_time $p] - [get_path_info -launch_time $p]}]
				set key [list $ram $func $port [format %.1f $ns]]
				set s [get_path_info -slack $p]
				if {![info exists n($key)]} {set n($key) 0; set worst($key) $s}
				incr n($key)
				if {$s < $worst($key)} {set worst($key) $s}
			}
			foreach_in_collection r $rams {
				if {[regexp $re [get_register_info -name $r] -> ram func port]} {set out($ram) 1}
			}
		}
		puts $f "RAMREG $group [get_collection_size $rams] $ends"
		set en [get_registers -nowarn "*|$group|*altsyncram:*|*ram_block*~CLOCK*_ENABLE*"]
		if {[get_collection_size $en] > 0} {
			foreach_in_collection p [get_timing_paths -setup -npaths 1 -to $en] {
				puts $f "RAMEN [get_path_info -slack $p] [format %.1f [expr {[get_path_info -latch_time $p] - [get_path_info -launch_time $p]}]] [get_collection_size $en] $group [get_node_info -name [get_path_info -from $p]]"
			}
		}
		foreach key [lsort [array names n]] {
			foreach {ram func port ns} $key break
			puts $f "RAMIN $worst($key) $ns $n($key) $ram $func $port"
		}
		foreach ram [lsort [array names out]] {
			set pat "[string map {\[ ? \] ?} $ram]|*"
			foreach_in_collection p [get_timing_paths -setup -npaths 1 -from [get_registers $pat] -to $regs] {
				puts $f "RAMOUT [get_path_info -slack $p] [format %.1f [expr {[get_path_info -latch_time $p] - [get_path_info -launch_time $p]}]] $ram [get_node_info -name [get_path_info -to $p]]"
			}
		}
	}
}
