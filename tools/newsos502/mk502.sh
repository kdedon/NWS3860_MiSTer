#!/bin/bash
# Rebuilds NEWS-OS 5.0.2U's tapes: Basic Packages, damaged in the dump, from the 5.0.2U dumps and 5.0.1U donors;
# Extended Packages with the pkgmap of bnu corrected.
# usage: mk502.sh ZIPDIR WORKDIR    (ZIPDIR holds 5.0.1U.zip and 5.0.2U.zip; their SHA1s are checked)
# Writes WORKDIR/out/5.0.2U_1_repaired.tap, 5.0.2U_2_repaired.tap (SIMH) and MANIFEST; checks every package against its pkgmap.
set -e
[ $# -eq 2 ] || { echo "usage: $0 ZIPDIR WORKDIR" >&2; exit 2; }
T=$(cd "$(dirname "$0")" && pwd); Z=$(cd "$1" && pwd)
(cd "$Z" && sha1sum -c --quiet) <<'SUMS' || { echo "$Z: 5.0.1U.zip or 5.0.2U.zip is not the one expected" >&2; exit 1; }
f51eee7869c12cbc53cba666d5df641a6ce92966  5.0.1U.zip
4774ff05e8c65e55b902e8865621fd13ecdd734b  5.0.2U.zip
SUMS
mkdir -p "$2"; cd "$2"
mkdir -p z f f1 d
unzip -qjo "$Z/5.0.2U.zip" '*/5.0.2U_1_try2.tap' -d z
unzip -qjo "$Z/5.0.1U.zip" '*/5.01U_1.tap' -d z
python3 -I "$T/split.py" z/5.0.2U_1_try2.tap f/t1_try2.
python3 -I "$T/split.py" z/5.01U_1.tap f1/u1.
rm -rf z
# ed: the readable start of the stream holds all of vi but its section headers
head -c 150016 f/t1_try2.11 | gzip -dc > d/ed_good.cpio 2>/dev/null || true
python3 -I -c "
import sys; sys.path.insert(0, '$T'); import cpio
d = open('d/ed_good.cpio', 'rb').read()
open('d/vi.cut', 'wb').write([x[3] for x in cpio.entries(d) if x[0] == 'root/usr/bin/vi'][0])"
python3 -I "$T/vifix.py" d/vi.cut d/vi.fixed
# face: the stream restarts at a CLEAR code at byte 115907; 2 bytes put the cpio headers on 4-byte bounds
python3 -I -c "
import sys; sys.path.insert(0, '$T'); import dec
out, pos, why = dec.decode(open('f/t1_try2.12', 'rb').read(), 115907)
open('d/face_tail.bin', 'wb').write(b'\0\0' + out)"
python3 -I "$T/build.py"
python3 -I "$T/split.py" out/5.0.2U_1_repaired.tap r.
python3 -I "$T/verify.py" r.01 $(for i in $(seq 2 16); do printf "r.%02d " $i; done)
rm -f r.* d/ed_good.cpio
# tape 2: the pkgmap of bnu gives a sum of its pkginfo that the file never had
mkdir -p z f2
unzip -qjo "$Z/5.0.2U.zip" '*/5.0.2U_2.tap' -d z
python3 -I "$T/split.py" z/5.0.2U_2.tap f2/t2.
rm -rf z
python3 -I "$T/build2.py"
python3 -I "$T/split.py" out/5.0.2U_2_repaired.tap r2.
python3 -I "$T/verify.py" r2.00 $(for i in $(seq 1 19); do printf "r2.%02d " $i; done)
rm -f r2.*
