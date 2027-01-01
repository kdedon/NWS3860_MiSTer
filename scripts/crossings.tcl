# crossings <file> <clock> <clock>: every register pair between two clocks, both ways.
#   CDC <pairs> <name> <name>        number of pairs between the two, cut ones included
#   CROSS timed|cut <from> -> <to>   timed: some path between them is checked; cut: a false path covers them
#   CDCERR <message>                 the list is not complete
# The pins of a RAM block count as one, <RAM>|ram. Ends with a netlist that has
# clocks only: to be called last.
proc cross_name {node} {
	set n [get_node_info -name $node]
	regsub {\|(altsyncram_\w+|dpram_\w+):auto_generated\|.*$} $n {|ram} n
	return $n
}
proc cross_pairs {f from to} {
	set max 1000000
	set n 0
	array set pairs {}
	foreach_in_collection p [get_timing_paths -setup -npaths $max -nworst 10000 -pairs_only -from_clock $from -to_clock $to] {
		incr n
		set pairs([cross_name [get_path_info -from $p]]\ ->\ [cross_name [get_path_info -to $p]]) 1
	}
	if {$n >= $max} {puts $f "CDCERR more than $max paths"}
	return [array names pairs]
}
proc crossings {f core pix} {
	if {[catch {
		foreach {from to} [list $core $pix $pix $core] {
			foreach p [cross_pairs $f [get_clocks $from] [get_clocks $to]] {set timed($p) 1}
		}
		# the same without the false paths and clock groups
		reset_design
		foreach p {FPGA_CLK1_50 FPGA_CLK2_50 FPGA_CLK3_50} {create_clock -period 20 [get_ports $p]}
		derive_pll_clocks
		update_timing_netlist
		foreach {from to name} [list $core $pix {core pixel} $pix $core {pixel core}] {
			foreach c [list $from $to] {
				if {[get_collection_size [get_clocks $c]] != 1} {error "clock $c not found"}
			}
			set all [cross_pairs $f [get_clocks $from] [get_clocks $to]]
			puts $f "CDC [llength $all] $name"
			foreach p [lsort $all] {
				puts $f "CROSS [expr {[info exists timed($p)] ? "timed" : "cut"}] $p"
				set seen($p) 1
			}
		}
		foreach p [array names timed] {
			if {![info exists seen($p)]} {puts $f "CDCERR only in the constrained list: $p"}
		}
	} msg]} {puts $f "CDCERR [string map {\n { }} $msg]"}
}
