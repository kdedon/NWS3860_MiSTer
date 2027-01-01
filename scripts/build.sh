#!/usr/bin/env bash
# Full build of the core: scripts/build.sh [revision, default NWS3860]
#
# Checks the sources, copies them to build/<revision>, so that work on them
# can go on, and compiles the copy. Stops after synthesis if a memory is not
# in the RAM blocks it should be in (post_map.py). The .rbf, .sof and reports
# go to output_files, with the sizes, timing and checks in <revision>_*.txt.
#   LIMIT_MIN=n   minutes before it is stopped, 120
#   BUILD_LOCK=f  hold flock f for the build; exit 4 if it is taken
#   LINT=0        skip the source checks
#   SEED=n        fitter seed, set in the build copy of the .qsf only
#   KEEP=1        leave build/<revision>, Quartus's database included, after a
#                 good build too, as a fit that fails a check does
# The next build deletes it.
# Exit: 0 good, 1 a check failed, 2 bad arguments, 3 machine too busy, 4 lock held
set -euo pipefail
repo="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
rev="${1:-NWS3860}"
[ -f "$repo/$rev.qsf" ] || { echo "no $rev.qsf" >&2; exit 2; }
work="$repo/build/$rev"; out="$repo/output_files"; area="$repo/output_files"; name="news-build-$rev"
image=theypsilon/quartus-lite-c5@sha256:f638634df509786bc7507dbcb45673acd6adf32e5278c7b4e64ce67ae8ac2c70

room() {
  local load free disk
  load=$(cut -d. -f1 /proc/loadavg); free=$(free -g | awk 'NR==2{print $7}')
  disk=$(df -BG --output=avail "$repo" | tail -1 | tr -dc 0-9)
  echo "load $load, ${free} GB memory and ${disk} GB disk free"
  [ "$load" -lt ${LOAD_MAX:-20} ] && [ "$free" -ge 12 ] && [ "$disk" -ge 20 ] || { echo "not starting" >&2; exit 3; }
}
room
if [ "${LINT:-1}" = 1 ]; then make -s -C "$repo/tb/news/shell" lint-core names; room; fi

if [ -n "${BUILD_LOCK:-}" ]; then exec 9>>"$BUILD_LOCK"; flock -n 9 || { echo "$BUILD_LOCK is held" >&2; exit 4; }; fi

# Runs on every exit, a timeout or an error included.
finish() {
  docker stop "$name" >/dev/null 2>&1 || true
  mkdir -p "$area" "$out"
  for s in map fit; do
    [ -f "$work/output_files/$rev.$s.rpt" ] || continue
    { cat "$work/output_files/$rev.$s.summary"; echo
      python3 "$repo/scripts/post_fit.py" --area "$work/output_files/$rev.$s.rpt"; } > "$area/${rev}_$s.txt" || true
  done
  [ -f "$work/output_files/$rev.post_fit.txt" ] &&
    { cat "$work/output_files/$rev.sta.summary"; grep -E "^(SLACK|ENTITY|PATH)" "$work/output_files/$rev.post_fit.txt"; } \
      > "$area/${rev}_sta.txt" || true
  cp "$work"/output_files/* "$out/" 2>/dev/null || true
  # A finished fit that failed a check is kept: the timing step can run again.
  if { [ $good = 0 ] || [ "${KEEP:-0}" = 1 ]; } && [ -s "$work/output_files/$rev.sta.summary" ]; then
    echo "kept $work, $(du -sh "$work" | cut -f1): delete it when it is not needed"
  else
    rm -rf "$work"
  fi
}
good=0
trap finish EXIT
trap 'exit 130' INT TERM

# An earlier build's files must not pass for this one's.
rm -rf "$work"; rm -f "$out/$rev".* "$out/${rev}_flow.log" "$area/${rev}"_{map,fit,sta,check}.txt
mkdir -p "$work/output_files" "$area"
cd "$repo"
find NWS3860.sv "$rev.qsf" "$rev.qpf" NWS3860.sdc files.qip rtl sys -type f ! -name "*~" -print0 | sort -z | xargs -0 md5sum > "$work/$rev.md5"
cp -a --parents NWS3860.sv "$rev.qsf" "$rev.qpf" NWS3860.sdc files.qip rtl sys "$work/"
(cd "$work" && md5sum --quiet -c "$rev.md5") || { echo "the sources changed while they were copied, start again" >&2; exit 1; }
if [ -n "${SEED:-}" ]; then printf 'set_global_assignment -name SEED %s\n' "$SEED" >> "$work/$rev.qsf"; fi
mv "$work/$rev.md5" "$work/output_files/"
cp scripts/post_fit.tcl scripts/ram_ports.tcl scripts/crossings.tcl "$work/"

echo "building $rev in $work"
ok=1; end=$((SECONDS + ${LIMIT_MIN:-120} * 60))
quartus() {    # shell commands, in the time that is left
  timeout "$((end > SECONDS ? end - SECONDS : 1))s" docker run --rm --name "$name" --memory=12g --memory-swap=12g --cpus=4 --cpu-shares=2048 \
    --user "$(id -u):$(id -g)" -e HOME=/work --volume "$work:/work" --workdir /work \
    "$image" nice -n 15 bash -c "set -e; q=/opt/intelFPGA_lite/quartus/bin; $1"
}
quartus '
    { $q/quartus_sh -t sys/build_id.tcl compile '"$rev $rev"'
      $q/quartus_map --read_settings_files=on --write_settings_files=off '"$rev -c $rev"'; } > output_files/'"$rev"'_flow.log 2>&1' || ok=0
if [ $ok = 1 ]; then
  python3 -B "$repo/scripts/post_map.py" "$work/output_files/$rev.map.rpt" | tee "$area/${rev}_check.txt" ||
    { echo "FAIL build: stopped before the fit"; exit 1; }
  quartus '
    { for x in fit asm; do $q/quartus_$x --read_settings_files=off --write_settings_files=off '"$rev -c $rev"'; done
      $q/quartus_sta '"$rev -c $rev"'; } >> output_files/'"$rev"'_flow.log 2>&1
    $q/quartus_sta -t post_fit.tcl '"$rev"' output_files/'"$rev"'.post_fit.txt > output_files/'"$rev"'.post_fit.log 2>&1' || ok=0
fi
# how Quartus built each RAM, for post_fit.py
(cd "$work" && find db -name 'altsyncram_*.tdf' -o -name 'dpram_*.tdf' | tar czf "output_files/$rev.ram_tdf.tar.gz" -T -) || true

o="$work/output_files"
if [ $ok = 0 ]; then
  echo "FAIL build (or ${LIMIT_MIN:-120} minutes passed)"
  grep -hE "^ *(Error|Critical Warning)" "$o/${rev}_flow.log" "$o/$rev.post_fit.log" 2>/dev/null | head -40 || true
  tail -20 "$o/${rev}_flow.log" 2>/dev/null || true
  exit 1
fi
cat "$o/$rev.fit.summary"
python3 "$repo/scripts/post_fit.py" "$o" "$rev" | tee -a "$area/${rev}_check.txt" || exit 1
[ -f "$o/$rev.rbf" ] || { echo "FAIL no $rev.rbf"; exit 1; }
good=1
echo "PASS build: $out/$rev.rbf"
