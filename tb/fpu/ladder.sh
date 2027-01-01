#!/usr/bin/env bash
# PASS/FAIL ladder over TestFloat vectors and random streams.
#   ladder.sh quick   RNE, level 1, enables cycled, a few random seeds
#   ladder.sh full    every rounding mode, enables cycled/off/all, level 1 plus
#                     a level-2 sample of the two-operand ops, 20 random seeds
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

MODE=${1:-quick}
TF=../../tools/cache/berkeley/testfloat/build/Linux-x86_64-GCC/testfloat_gen
BIN1=obj_dir/nan1/Vr3010_fpu
BIN0=obj_dir/nan0/Vr3010_fpu
LOG=obj_dir/ladder.log
: > "$LOG"
pass=0; fail=0

step() {  # name, command...
  local name=$1; shift
  local out
  out=$("$@" 2>&1 | tail -n 4)
  if grep -q '^PASS' <<<"$out"; then
    pass=$((pass + 1)); grep '^PASS' <<<"$out" | tee -a "$LOG"
  else
    fail=$((fail + 1)); echo "FAIL $name" | tee -a "$LOG"; echo "$out" | tee -a "$LOG"
  fi
}

vec() {  # op, rm, en, testfloat args...
  local op=$1 rm=$2 en=$3; shift 3
  local rmf=(-rnear_even -rminMag -rmax -rmin)
  step "$op rm=$rm en=$en" bash -c "$TF -tininessbefore -exact ${rmf[$rm]} $* | \
    $BIN1 --op $op --rm $rm --en $en --seed $((rm * 7 + ${#en}))"
}

cmpvec() {  # f32|f64, nan policy
  local bin=$BIN1; [ "$2" = 0 ] && bin=$BIN0
  step "$1_cmp nan=$2" bash -c "$TF $1_eq | $bin --op $1_cmp --cmp-nan-traps $2 --en cycle"
}

TWO="f32_add f32_sub f32_mul f32_div f64_add f64_sub f64_mul f64_div"
ONE="i32_to_f32 i32_to_f64 f32_to_f64 f64_to_f32 f32_to_i32 f64_to_i32"

if [ "$MODE" = quick ]; then
  for op in $TWO $ONE; do vec "$op" 0 cycle "$op"; done
  for f in f32 f64; do cmpvec $f 1; cmpvec $f 0; done
  step "f32_unary" bash -c "$TF f32_to_f64 | $BIN1 --op f32_unary --en cycle"
  step "f64_unary" bash -c "$TF f64_to_f32 | $BIN1 --op f64_unary --en cycle"
  for s in 1 2 3; do
    step "rand seed=$s nan=1" $BIN1 --op rand --seed $s --rm $((s % 4)) --n 1000
    step "rand seed=$s nan=0" $BIN0 --op rand --seed $s --rm $((s % 4)) --n 1000 --cmp-nan-traps 0
    step "rand seed=$s ce=60" $BIN1 --op rand --seed $s --rm $((s % 4)) --n 1000 --ce 60
  done
else
  for rm in 0 1 2 3; do
    for en in cycle 0 all; do
      for op in $TWO; do vec "$op" $rm $en "$op"; done
      for op in $ONE; do vec "$op" $rm $en -level 2 "$op"; done
    done
    for op in $TWO; do vec "$op" $rm cycle -level 2 -n 300000 -seed $((rm + 11)) "$op"; done
  done
  for f in f32 f64; do
    cmpvec $f 1; cmpvec $f 0
  done
  step "f32_unary" bash -c "$TF -level 2 f32_to_f64 | $BIN1 --op f32_unary --en cycle"
  step "f64_unary" bash -c "$TF -level 2 f64_to_f32 | $BIN1 --op f64_unary --en cycle"
  for s in $(seq 1 40); do
    step "rand seed=$s nan=1" $BIN1 --op rand --seed $s --rm $((s % 4)) --n 5000
    step "rand seed=$s nan=0" $BIN0 --op rand --seed $s --rm $((s % 4)) --n 5000 --cmp-nan-traps 0
    step "rand seed=$s ce=60" $BIN1 --op rand --seed $s --rm $((s % 4)) --n 5000 --ce 60
  done
fi

echo "ladder $MODE: $pass PASS, $fail FAIL" | tee -a "$LOG"
[ "$fail" = 0 ]
