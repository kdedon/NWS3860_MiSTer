# Theory of operation

How the NWS-3860 core works, for whoever maintains it.

```
NWS3860.sv (emu)  hps_io, OSD, PLLs, video and audio out, UART
 n38_top          clock enables, resets, ROM loader, SDRAM and DDR3 ports
  n38_mem         SDRAM arbiter and address map
  n38_core        the machine
   r3000_r3010    R3000A + R3010A                    n38_cpu_io   R3000 bus decode, registers
   n38_iop_cpu    AP68030                            n38_iop_io   68030 bus decode, devices
   news_dmac0266 x2, news_cxd1180 x2, news_disk, news_tape, news_cdda   SCSI
   news_fdc, kmin_scc, news_hid, news_rtc62421, news_sound, news_mix, kmin_lance, news_net
   news_nwb512, news_rot512, news_nwb225, news_qpdm, news_ramdac, news_fbscan, news_swap
```

## Clocks and resets

| Domain | Clock |
|---|---|
| C | `clk`, 100 MHz, every clock |
| E | `clk`, registers that load only with `ce` |
| P | `clk_pix`: 70.7 MHz for the NWB-512 (1106 x 1066, 59.97 Hz), 86.748 MHz for the NWB-225A (1360 x 1056, 60.40 Hz), 108 MHz for VESA 1280x1024. Its own PLL, `rtl/pll/pll_vid.v`, set by `news_pixclk` through the framework's reconfiguration port |

- `ce` steps the R3000: high on `num` of every `den` clocks (`r3000_throttle`), 20 to 50 MHz.
- The 68030 has its own enables: `ce` every fifth clock (20 MHz) or fourth (25 MHz), and `ce_f` two clocks later for
  the registers the 68030 changes on its falling edge.
- C to P: single levels through `news_sync`, memory through dual-clock RAM with Gray pointers, wider values held with a
  toggle. The SDC bounds these paths at 9 ns.

| | `por_n` | `rst_n` |
|---|---|---|
| Low | power-up until the PLL locks | also OSD reset, the reset button, a boot file's load, until the SDRAM is ready and `boot0.rom` and `boot1.rom` are in; at least 256 clocks |
| Holds | SDRAM controller (refresh goes on, RAM is kept), loader, image state of `news_disk` and `news_fdc`, the RTC's time | both CPUs and every device register |

## Memory

All clients use byte addresses `[26:2]`. Main RAM and the ROMs are in SDRAM at 100 MHz (tRCD two clocks, 20 ns).

| Range | Contents |
|---|---|
| 0000000 up | main RAM, 16, 32, 48 or 80 MB |
| 7C00000-7C0FFFF | monitor EPROM |
| 7D00000-7D3FFFF | IOP RAM, 256 KB |
| 7E00000-7E7FFFF | NWB-512 frame memory, 512 KB |
| 7E80000-7EBFFFF | NWB-512 kanji ROM |
| 7F00000-7FFFFFF | NWB-225A font ROM |
| anything else below 7C00000 | no memory: reads give FFFFFFFF, writes are dropped |

`n38_mem` is the only place that remaps. It puts the 4 MB from 7C00000 at the top of the module: 1C00000 on a 32 MB
module, 3C00000 on 64 and 128 MB. With 80 MB, main RAM 3C00000-3FFFFFF goes to the module's last 4 MB instead, so no
4 MB of the module serves two ranges. Past the fitted size writes are dropped and reads give FFFFFFFF, which the
monitor's sizing reads as a mismatch.

Clients, in priority: scan-out (`fs_`), the two DMACs (`d0_`, `d1_`; not twice running while anything waits), then the
R3000 (`r_`), the 68030 (`im_`), the raster engine (`fg_`) and the ROM loader in turn. `req` and its payload hold
until the last `ack`; reads are bursts of 1 to 8 words, writes one word.

**Test and set.** RAM is also seen 128 MB higher, by both processors. A longword read there returns the old word and
sets bits 31:24 to 80h, with no other client between; a write changes bits 31:24 only. Software tests bit 31.

**DDR3.** `ddr_arb` has two ports: the first, with priority, for the NWB-225A's frame memory at byte 30800000 (2 MB,
a byte a pixel) and the NWB-512's copy for the scaler at 30C00000; the second shared by the network ring and the disks'
blocks (`news_ddr_share`), each waiting for at most one burst of the other.

**Boot files.** Main sends `bootN.rom` at ioctl index N x 40h; bytes past a file's size are dropped.

| File | Index | Size | Contents | To |
|---|---|---|---|---|
| boot0.rom | 00 | 64 KB | monitor EPROM | 7C00000 |
| boot1.rom | 40 | 256 | ID ROM, one nibble a byte on bits 3:0 | the core's RAM |
| boot2.rom | 80 | 256 KB | NWB-512 kanji ROM | 7E80000 |
| boot3.rom | C0 | 1 MB | NWB-225A font ROM | 7F00000 |

The machine starts once boot0.rom and boot1.rom are in whole; loading any boot file resets it. No FC entries: there is
one known revision of each ROM, and other kanji ROMs go into boot2.rom through `mkbootrom.py`. Should one be added, it goes
on a sub-page and writes a region no bootN.rom writes.

## The R3000 side

The CPU is a five-stage R3000A pipeline (F D E M W) with one stall for the whole pipeline, 64-entry TLB behind two
micro-TLBs, 64 KB instruction and data caches of one word a line, and the R3010A on coprocessor 1.

| Address | Register |
|---|---|
| 18000000 | W parity check enable; R pending interrupts: bit 1 HPU, bit 0 IOP |
| 18000004 | W 100 Hz timer enable; 0 clears its interrupt. 18000104 is the same register |
| 18000020, 24 | W interrupt the IOP, the HPU |
| 18000040 | W 1 ends the boot window |
| 18000044 | W HPU interrupt enable |
| 18000060, 64 | W clear the interrupt from the IOP, the HPU |
| 18000080, 84 | W LEDs |
| 1C000000 | R address of a failed write |
| 1F000000-1FFFFFFF | boot window: RAM with A28-A24 = 0, so the reset fetch at 1FC00000 reads 00C00000 |

| Cause pin | Source |
|---|---|
| Int0 | HPU |
| Int1 | IOP |
| Int2 | 100 Hz timer |
| Int3 | FPU |
| Int4 | write to nothing |
| Int5 | parity, never raised |

- CpCond0 is true while the write buffer holds data; `wb_flush` loops on it. The buffer is four entries deep.
- A read of nothing takes a data bus error exception.
- The R3000 is held in reset until the 68030 writes its run register.

## The I/O processor

The 68030 is AP68030 with three build options left at their defaults (`AP030_COPROC` off, so F-line instructions
trap; data cache on; 22 ATC entries). NEWS-OS's IOP kernel uses its MMU (4 KB pages, long and short descriptors,
limits, PTEST, PFLUSH), TT0 and TT1, both caches with write allocate, and edits bus error frames before RTE. A bus cycle
takes at least three processor clocks; burst fills are never acknowledged. Memory returns whole longwords.

Timing: two clocks between registers of the CPU, four between registers stepped by `ce`, single cycle to or from
anything outside it.

| Address | Device |
|---|---|
| 00000000 | RAM, or the EPROM after reset until ROMDIS |
| 08000000 | test-and-set image of main RAM |
| 18000000-1803FFFF | IOP RAM |
| 20000000 | EPROM |
| 22000000-07 | W power off, ROMDIS, parity enable, 100 Hz enable, software interrupt, AST enable, LEDs |
| 22800000-19 | W R3000 and HPU run, interrupt them, enable and clear their interrupts |
| 23000000 | R INTST |
| 23800000 | R interrupts from the R3000 (bit 0) and HPU (bit 1) |
| 24000000-07 | N82077 floppy controller; 24000105 its pseudo-DMA port |
| 26040000-03 | parallel port |
| 26080000, 260C0000 | CXD1180 SCSI controllers 0 and 1 |
| 26100000-07 | keyboard and mouse |
| 26140000-03 | SCC: channel B at 0, A at 2; control at +0, data at +1 |
| 26180000-0F | RTC62421 |
| 261C0000 | beep frequency |
| 26200000-3FFF | LANCE RAM, 16 KB |
| 262C0000 | audio interface |
| 26300000-03 | Am7990 LANCE |
| 26340000 | R PARK status |
| 26380000 | W floppy index divide |
| 28000000, 2A000000 | DMAC 0266 0 and 1 |
| 2C000000-FF | ID ROM |
| 2C000100 | R DIP switch |
| 2E000000-2EFFFFFF | I/O slots: NWB-512 at 2EF00000, color board at 2E700000 |

A31-A30 are ignored. An address in the slot space that no board decodes gives a bus error after 20 us; main RAM above
the fitted size gives none.

**INTST** (1 = pending):

| Bit | 7 | 6 | 5 | 4 | 3 | 2 | 1 | 0 |
|---|---|---|---|---|---|---|---|---|
| Source | parity | SCSI 0 | SCSI 1 | R3000 or HPU | LANCE | floppy | parallel | slot |
| Level | 7 | 4 | 4 | 4 | 4 | 3 | 3 | 3 |

Level 7 also has the floppy DRQ, 6 the 100 Hz timer, 5 the SCC (its own vector) and keyboard and mouse, 2 the software
interrupt, 1 AST: the first bus cycle in user state while AST is enabled. All but the SCC are autovectored.

## Devices

**DIP switch** (0 = on). Bits 2:0 pick the console: 111 serial, 011 NWB-512, 110 NWB-225A, 000 the first found.
Bit 3 boots from floppy, 4 autoboot, 5 diagnostic. The OSD sets them; they are read at reset.

**ID ROM.** 128 bytes in nibbles: net ID, Ethernet address (08 00 46 ...), model and serial fields, each block with a
checksum, and a sum of all longwords of 0.

**SCSI.** Two DMAC 0266 channels, each with a 129-entry map of 4 KB pages, move bytes between memory and a CXD1180, an
NCR 5380 with Sony's extensions. Bus 0 has three targets on one engine (`news_disk`): hard disk at ID 0, MO at ID 4,
CD-ROM drive at ID 6; the tape drive is ID 5 (`news_tape`). The DMAC's end of transfer is the CXD1180's interrupt, as
on the board. The CXD1180's busy error (MODE bit 2 with BSY false) interrupts at once, also on a bus that is already
free. Targets never disconnect; data goes through a 4 KB buffer, up to 8 blocks an image access. Blocks move through
DDR3 (`kmin_scsi_ddr`) when Main offers it, else as bytes over `sd_buff_*`. A new image during a command ends it
with UNIT ATTENTION.

**Disk swap guard.** A new image, or none, for the hard disk after a data command since reset holds the processors
until the next reset; the disk then answers NOT READY. The MO and CD-ROM are never held.

**CD-ROM.** Sony CDU-541, type 05. SCSI-1 commands, Sony's C0-C8 (eject, TOC, Q channel, header, play), and the SCSI-2
audio commands 42-4B. Blocks of 512 (default), 1024 or 2048 bytes of the sectors, or 2336 and 2340 of the raw frames.
Main gives the image three windows: sectors by disc address from 0, raw 2352-byte frames at block 8000_0000 + 5f,
and the TOC at C000_0000. `news_cdda` plays audio; `news_mix` adds it to the other sound, a full-scale disc at
-12.1 dBFS so the sum never clips, then the OSD's attenuation.

**Tape.** Archive VIPER 150 (QIC-150) on a SIMH image, 512-byte blocks, densities 00, 05, 0F and 10. Writes are taken at
the beginning of tape or where a forward operation left it; each record, file mark and erase is followed by an
end-of-data marker. A record that would leave less than 12 bytes is refused with end of medium. A 4 KB window buffers
writes; what a write command wrote is in the file before its status.

**Floppy.** N82077 with one 3.5 inch drive: 500 kbit/s for 18 sectors (1.44 MB), 250 kbit/s for 9 (720 KB). DMA is
pseudo-DMA, polled at 24000105. DOR 9C ejects. Index divide stretches the controller's sector search; it is ignored.
The image goes over `sd_buff_*`.

**Serial.** Z85C30 (`kmin_scc` with two k8000 Z8030 channels, asynchronous only). Channel A is the console, on the
MiSTer UART.

**Keyboard and mouse.** 26100000: key data, status, key interrupt enable, key reset, bell, mouse data, mouse interrupt
enable, mouse reset. Status bits 7 and 6 are 1 while key or mouse data waits, bits 3 and 2 then 0. PS/2 keys map to
NWP-411 key numbers, bit 7 set on release (`news_hid`, `scripts/gen_kbd_map.py`). A mouse report is three bytes:
buttons and signs, dx, dy.

**RTC62421.** One BCD digit a register, set from the MiSTer's clock; it keeps time through a reset. The year has two
digits.

**Audio interface** at 262C0000 (`news_sound`), the NWA-033's registers: a 32 KB FIFO, playback of 8 and 16-bit PCM
at 8, 9.45, 18.9 and 37.8 kHz, mono or stereo, and CD-ROM XA ADPCM (4 bits at the three XA rates, 8 bits at 37.8 kHz)
with de-emphasis. 16-bit samples are big-endian, left first. Interrupts on level 3 through the slot line: recording
above threshold, playback below threshold, ADPCM stopped, FIFO empty, FIFO full. Volume per channel, 0 to -31.5 dB in
0.5 dB steps, 0 dB at power-up. Recording gives silence at the true rate.

**Beep.** A write other than 0 to 26100004 sounds 1 kHz for 50 ms, or 2 kHz when bit 0 of 261C0000 is 0.

**Ethernet.** `kmin_lance` (Am7990 at frame level) streams bytes to `news_net`, which gathers each frame in a 2 KB
buffer and writes it to one of 8 slots of a ring in DDR3 at byte 30400000, then advances a counter; Main does the same
the other way. The ring has no FCS; the LANCE adds one. Main finds the ring by the core's name, a magic word and a
configuration word with the interface and the station address from the ID ROM. With Network interface Off the core makes no
DDR3 access and the LANCE's frames are lost. A reset finishes the burst under way and starts the ring with a new epoch.
Received frames under 60 bytes are padded.

## Display boards

Each board is found by a byte read without bus error at its base; neither has an ID register.

**NWB-512** (`news_nwb512`): 2048 x 2048 x 1 frame memory in SDRAM, 816 x 1024 shown at 70.7 MHz, a raster engine
(copy with shift, mask and 16 functions, either direction), the kanji ROM window at 2EFC0000, a dimmer. Two colors:
0 white, 1 black. Line RAM between the core and pixel clocks.

**NWB-225A** (`news_nwb225`) with the NWB-280: 2048 x 1024 bytes in DDR3, 1280 x 1024 shown at 86.748 MHz through a
Bt458 (`news_ramdac`, 256 of 16.7 million colors), the font ROM window at 2E600000.

**NWB-251** (`news_qpdm`): the same frame memory and Bt458 with two Am95C60 QPDM drawing chips, four planes each. The
21 instructions NEWS-OS uses, the instruction FIFO (16 words), Block In and Out FIFOs (4), status, the FRAMEI, VBLKI,
IDLEI and DMXI interrupts, the font window and the control register. Lines step the minor axis when the error term is
above 0; Output Block words with both chips active are ORed. The board ROM, the core's own, holds the header the kernel
reads (00000107, ID 1) and a directory with no module.

**Both boards.** One board drives the video output and the analog port; the other is drawn by the scaler's frame buffer
mode from DDR3, on HDMI only. The NWB-225A's frame memory is in DDR3 already, its Bt458 writes also go to the scaler's
palette. For the NWB-512 the line fetch also writes each longword to 30C00000 as 32 bytes of 0 or 1, 1024 a line; a
missed line is copied a frame later. The board behind the scaler takes its vertical interrupt from a raster counted in
core clocks (`news_vtiming`). Whether one or two boards are fitted is read at reset.

Changing the board on HDMI (`news_swap`) starts at a frame's end and keeps each board's vertical interrupt once a frame.
A is the board on the video output, B the one on HDMI:

1. B's own raster is held at the end of its vsync.
2. When A ends its vsync, A's interrupt moves to a core-clock raster that starts from the same place. The pixel clock is
   set for B.
3. B's core-clock raster stops at the end of its next vsync; once the pixel clock is set, B's own raster goes on from
   there and the video output shows B.
4. The scaler changes to A in HDMI's vertical blanking: at once for the NWB-225A, after a whole frame of the copy for
   the NWB-512. Its palette is filled from a copy of the Bt458's 256 colors.

Analog has no sync for up to a frame and the PLL's setting, about 17 ms; that frame of B is longer, none is lost or
doubled. With `direct_video` the board named for HDMI drives the core's output, so HDMI and analog show it. With
one board on both outputs the frame buffer is off from HDMI's next vertical blanking, and the scaler takes the video
output.

**Two color boards.** With NWB-225A+251, `news_nwb225` is both boards: the NWB-251 answers in slot 7 alone (ROM
2E6E0000-3F, registers 2E6F0000-3E, no font window), the NWB-225A everywhere else. The NWB-251's frame memory is at
30E00000. The NWB-225A's engine and the QPDMs share the board's DDR3 port, handed over between bursts when the other
asks. One scan-out serves the video output: it takes the other frame memory as it starts fetching line 0, and the
other Bt458's colors as its vertical sync ends, so the change shows from a frame's first line. Both boards take
their vertical interrupt from that raster, so a change of board (`news_cswap`) moves no interrupt. The scaler shows
the other board from DDR3 and changes in HDMI's vertical blanking; `news_fbpal` keeps both palettes and replays the
one now shown.

Both color boards' frame memories are then interleaved at 31000000 (`news_cmap`, on the board's DDR3 port after its
arbiter): lines of 4096 bytes, NWB-225A pixels 0-1279, NWB-251 0-1279, NWB-225A 1280-2047, NWB-251 1280-2047. The
engine's and the QPDMs' bursts stop at pixel 1280; the scan-out's are aligned to it. The scaler shows one board, 1280
wide, or both side by side, 2560 x 1024, with the NWB-251's colors at palette entries 256-511, which the framework's
scaler takes for source columns 1280 and up.

**Three boards.** With NWB-225A+251 and the NWB-512, the NWB-512 drives the video output on its own raster and both
color boards are behind the scaler on the core-clock raster, their scan-out idle. All three slot windows answer;
the slot interrupt is their OR. NEWS-OS 4.1 probes the NWB-512, the NWB-225A and the NWB-251 in that order.

**Mono rotate** (`news_rot512`). A line of the turned picture is a column of the frame memory. The board reads bands of
64 columns, two longwords from each of the 1024 lines, into a band RAM of two banks; lines are made from one bank while
the other fills, so the picture lags the frame memory by one to two bands (1 to 2 ms). On the video output the turned
picture sits in the NWB-225A's raster (1360 x 1056 at 86.748 MHz, black round it), so the board's vertical interrupt is
60.4 Hz there. A change is taken where the next vertical blanking starts; the fetch restarts from line 0, so the first
frame after it is whole. When the pixel clock changes, the board's raster and picture are held by a clock enable from
before the PLL is set until it has been locked for 330 us; the output stays in blanking about a millisecond longer.

**VGA timing VESA.** The NWB-512 on analog runs 1688 x 1066 at 108 MHz (front porch 48 and 1, sync 112 and 3, back
porch 248 and 38, positive syncs, 60.02 Hz), the picture in the middle, the black outside DE. The guest's vertical
interrupt follows the raster shown.

**Border** (`news_fbsize`). The scaler draws the picture smaller and its black round it is the border; the video output
is unchanged. On: picture and porches, as a CRT shows the raster. Extended: the picture at the largest of 2, 3/2, 5/4
and 1 that fits the display, the porches cut at its edge.

| Board | H front, sync, back | V front, sync, back | On |
|---|---|---|---|
| NWB-512 816 x 1024 | 64, 96, 130 | 3, 3, 36 | 1010 x 1063 |
| NWB-512 turned 1024 x 816 | 144, 32, 160 | 107, 3, 130 | 1328 x 1053 |
| NWB-225A 1280 x 1024 | 16, 32, 32 | 3, 3, 26 | 1328 x 1053 |
| NWB-512 at VESA, either way | 48, 112, 248 | 1, 3, 38 | 1576 x 1063 |

| Display | NWB-512 | turned | NWB-225A |
|---|---|---|---|
| 1280 x 720 | as On, Normal | as On, Normal | as On, Normal |
| 1920 x 1080, 1920 x 1200 | 1 | 5/4 | 1 |
| 2560 x 1440, 2560 x 1600 | 5/4 | 3/2 | 5/4 |
| 3840 x 2160 | 2 | 2 | 2 |

## Fit and build checks

`scripts/build.sh` stops after synthesis (`post_map.py`) on a memory built in logic, a `ce_ram` or `ce_lutram` in the
wrong RAM, or an `altsyncram` or `altdpram` setting Quartus changed. After the fit `post_fit.py` and `post_fit.tcl` fail
it on negative slack at any corner, an SDC pattern that finds nothing, an illegal clock, a PLL without its settings, a
block RAM port of a CPU or the SCC whose registers are neither behind a clock enable nor timed at one clock, a path
between the core and pixel clocks that ends anywhere but the first register of a `news_sync`, the line RAM or the
framework's own crossings, and an SDRAM pin whose register is not in its I/O cell.

The SDC's multicycles match registers by name: in `n38_cpu_io` a register is named `ce_*` if and only if it loads only
with `ce`; `tb/news/shell/check_ce.sh` checks it.

## Simulation

Verilator benches. Most have `make faults`, which plants faults the bench must catch:

| Bench | Covers |
|---|---|
| `tb/cpu`, `tests/cpu` | R3000 and R3010 against the ISS in lockstep and against GXemul traces; random tests |
| `tb/fpu` | R3010 against SoftFloat and TestFloat |
| `tb/sdram` | the SDRAM path against a timing-checking SDRAM model |
| `tb/news/iop_cpu` | the 68030 on the IOP bus: byte lanes, bus errors, MMU, caches, TAS, CAS |
| `tb/news/core` | `make lint`; the whole machine running the monitor and NEWS-OS (needs `NWS_DATA` with `roms/` and `media/`) |
| `tb/news/shell` | the emu shell, clocks, video out, the OSD bits; `make names` checks the SDC names |
| `tb/news/scsi` | DMAC, CXD1180, disk, CD-ROM and floppy targets, with Main's code when `MAIN` names a Main tree |
| `tb/news/tape`, `sound`, `net` | tape drive, audio interface and mixer, Ethernet ring |
| `tb/news/fb`, `fb225`, `qpdm`, `vid225`, `rot`, `dual`, `border` | the boards, their scan-out, rotation, both boards, border sizes; `fb225` `make two`: the two color boards against both models |
