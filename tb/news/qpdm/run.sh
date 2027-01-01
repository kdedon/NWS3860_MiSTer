#!/bin/bash
# run.sh "SEEDS" OPS [LOG...]: random streams, then logged ones (from zeros)
cd "$(dirname "$0")" || exit 1
obj=${OBJ:-obj}; o=out/$(basename "$obj"); mkdir -p $o; fail=0
one() {   # name stream init
  python3 -I qpdm_model.py "$2" --init "$3" --mem $o/$1.exp --outw $o/$1.outw > $o/$1.model || { echo "FAIL $1: model"; return 1; }
  if timeout 1800 nice $obj/Vnews_qpdm +stream="$2" +init="$3" +expect=$o/$1.exp +outw=$o/$1.outw +seed=${1//[^0-9]/} > $o/$1.log 2>&1 \
     && grep -q '^PASS' $o/$1.log; then echo "$1: $(grep '^PASS' $o/$1.log)"
  else echo "$1: $(grep -m1 FAIL $o/$1.log || tail -1 $o/$1.log)"; return 1; fi
  rm -f $o/$1.exp
}
for s in $1; do
  python3 -I gen.py $s $2 $o/r$s.str $o/r$s.init && one r$s $o/r$s.str $o/r$s.init || fail=1
  rm -f $o/r$s.init
done
shift 2
head -c $((2048 * 1024)) /dev/zero > $o/zero.init
for l in "$@"; do n=log_$(basename "$l" | tr -c 'a-zA-Z0-9_\n' _); one $n "$l" $o/zero.init || fail=1; done
rm -f $o/zero.init
[ $fail = 0 ] && echo "PASS all" || { echo "FAIL"; exit 1; }
