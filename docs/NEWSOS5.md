# NEWS-OS 5.0.2U on the NWS-3860

Sony's SVR4 for NEWS, January 1993. It is installed on the core from its two tapes, Basic Packages and Extended
Packages, after they are repaired.

## Use

`bo hd(0)` at the monitor. Log in as `root`, no password; `setup` is Sony's first-time login (names, date,
passwords). The display must be the console: NEWS-OS takes the frame buffer from the console switch.

## X

| Board | 5.0.1U | 5.0.2U |
|---|---|---|
| NWB-512 | no X driver | X |
| NWB-225A | no X driver | X |
| NWB-251 | X (`qfbc` in Sony's kernel) | X |

5.0.1U's post-install script writes `/dev/qfbc0 PseudoColor` into `/etc/X0.screens`. The console's `/dev/fb0` does not
answer the X server there. With the NWB-251: `Boards` NWB-512 + NWB-251, so that the monitor's console is on the
NWB-512.

## The tape images

| File | Size | SHA1 |
|---|---|---|
| `5.0.1U.zip` | 422,709,982 | `f51eee7869c12cbc53cba666d5df641a6ce92966` |
| `5.0.2U.zip` | 283,509,832 | `4774ff05e8c65e55b902e8865621fd13ecdd734b` |

They hold SIMH dumps of the tapes. Both dumps of 5.0.2U's Basic Packages tape are damaged; the repair uses
`5.0.2U_1_try2.tap`, `5.0.2U_2.tap` and, from 5.0.1U, `5.01U_1.tap`.

## Repairing 5.0.2U's tapes

    tools/newsos502/mk502.sh ZIPDIR WORKDIR      # about 10 s, 240 MB in WORKDIR

`ZIPDIR` holds the two zips; the script checks their SHA1 and stops if one differs. It needs Python 3, `bash`,
`sha1sum`, `unzip`, `gzip` and `head`, and runs nothing from the zips. It writes:

- `WORKDIR/out/5.0.2U_1_repaired.tap`: Basic Packages, rebuilt.
- `WORKDIR/out/5.0.2U_2_repaired.tap`: Extended Packages, one pkgmap corrected.
- `WORKDIR/out/MANIFEST`: each file of the repaired packages with its source, size, sum and SHA1.

It then checks every package on both tapes against its pkgmap, `pkginfo` included: each line ends in `OK`, 15 lines for
tape 1 and 19 for tape 2. The output is Sony's software: keep it to yourself.

| Package | Lost in the dump | Repair |
|---|---|---|
| `ed` | the last 2 of 296 records | `vi`'s section headers 2 to 18 (672 bytes) are rebuilt from its dynamic table, its symbols and the layout of `ctags`, to the size and sum in the pkgmap (258952, 37351). `/usr/lib/expreserve` and `/usr/lib/exrecover` come from 5.0.1U |
| `face` | the start of the stream | decoding restarts at a CLEAR code (byte 115907), with 2 bytes in front to put the cpio headers on 4-byte bounds: 52 files of 5.0.2U. 215 more are the same in 5.0.1U by size and sum. From 5.0.1U: `postremove`, `/home/oasys/bin/termtest`, and in `/home/vmsys/bin/` `chkperm` `creaserve` `delserve` `face` `facesuspend` `listserv` `mnucheck` `modserv` `slash` |
| `bnu` (tape 2) | nothing | the pkgmap gives `pkginfo` sum 12298; the file, in both copies on the tape, has 12288, so pkgadd refuses the package. That number is changed in both pkgmaps |

The 13 files from 5.0.1U are static COFF programs, which 5.0.2U's kernel runs beside its ELF programs. The pkgmaps of
`ed` and `face` get their sizes and sums; nothing else in them changes. The rebuilt archives end with a trailer of link
count 1, as Sony's cpio writes it, and are compressed again in `compress` format.

## Tapes on the core

The drive at SCSI ID 5 is an Archive VIPER 150. It reads and writes the SIMH image in place, so the image never grows.

- A blank tape: `python3 -I tools/mktape.py 150 blank.tap`, 150 MB of end-of-data markers. Copy it to the MiSTer
  full-size, not sparse.
- A read-only file, or one that is not whole 512-byte blocks, is write protected.
- Writes, file marks and erase are taken at the beginning of the tape or where a forward read, space or write left it,
  as on a QIC drive: `tar` after a rewind, or after `mt fsf` to append.
- Each record, file mark and erase is followed by an end-of-data marker, so a later read stops there.
- A record that would leave less than 12 bytes behind it is not written: `st` reports ENOSPC. File marks still fit.

## Installing 5.0.2U

The tape's boot area holds code for the one-CPU NEWS, and its miniroot has no kernel for the NWS-3860. So a disk is made
first from tape 1, with the miniroot in partition 1:

    python3 -I tools/newsos502/mkdisk.py WORKDIR/out/5.0.2U_1_repaired.tap newsos502.img   # 1.4 GB, sparse

It writes the label (2099 cylinders, 17 heads, 76 sectors: `/` 102 cylinders, swap 104, `/usr` the rest), the boot
blocks, and into the miniroot the NWS-3860's kernel, `mrx` and `boot` from the core package, with a shell on the console
at start.

1. Copy `newsos502.img` and the two repaired tapes to the MiSTer. OSD: `SCSI 0 disk` the image, `SCSI 5 tape`
   `5.0.2U_1_repaired.tap`. Reset.
2. At `NEWS>`: `bo hd(0,0,1)`. The miniroot starts to `#`.
3. At `#`, one line each:

   ```
   PATH=/sbin:/etc:/usr/sbin:/usr/bin:/usr/ucb; export PATH
   cd /stand/mdec; mv boot00.dual boot00; mv boot0.dual boot0; cd /
   newfs /dev/rsd000 < /dev/null; newfs /dev/rsd003 < /dev/null
   dd if=/dev/nqic of=/dev/null bs=32k
   /sbin/bcheckrc 0 1 /dev/qic /dev/nqic unix
   ```

   The `dd` moves the tape past its boot area, as the miniroot has no `mt`.
4. The installer's questions:

   | Question | Answer |
   |---|---|
   | `Enter (1/2/3/4)` | `4`, own package set |
   | `Install Fortran`, `Pascal`, `C++ Development Set` | `n` (not on these tapes) |
   | every other `Install ...` | `y` |
   | `Confirm` | `y` |
   | `Modify` | `n` |
   | sectors per track, tracks per cylinder, cylinders, if asked | `76`, `17`, `2099` |
   | partition for `/usr` | `3` |
   | `/usr/var` | `1` |
   | `make all the file systems` | `y` |
   | `Insert the Basic Packages Tape` | `y` |
   | `Insert the Extended Packages Tape` | mount `5.0.2U_2_repaired.tap` at `SCSI 5 tape`, then `y` |
   | `install the Fortran` or `Pascal package` | `s` |

   It ends at `NEWS>`.
5. `bo hd(0)`, log in as `root`, run `setup`.
