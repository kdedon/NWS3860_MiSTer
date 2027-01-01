# Sony NWS-3860 for MiSTer

The Sony NEWS NWS-3860, a UNIX workstation of 1989: an R3000A with its R3010A FPU runs NEWS-OS, and a 68030 I/O
processor runs the devices. It runs NEWS-OS 4.1R with X, and NEWS-OS 5.0.1U and 5.0.2U.

- R3000A and R3010A at 20 MHz as the original, or up to 50 MHz; 68030 at 20 or 25 MHz.
- 16, 32, 48 or 80 MB of main memory.
- NWB-512 monochrome board, 816 x 1024; NWB-225A color board, 1280 x 1024 in 256 colors, or the NWB-251 with its two
  QPDM drawing chips. Any one, two or all three; HDMI and analog each show one, or the two color boards side by side.
- SCSI hard disk, MO disk, CD-ROM drive with CD audio, QIC tape drive; 3.5 inch floppy drive.
- Keyboard, mouse, serial console, built-in audio and beep, Ethernet.

## Screenshots

| | |
|---|---|
| ![NEWS-OS 4.1R desktop](docs/screenshots/desk1.png) | ![X on the NWB-512](docs/screenshots/x11.png) |
| NEWS-OS 4.1R on the NWB-512: sxsession, file manager and xterm | X on the NWB-512: xclock, ico and xterm |
| ![NWB-225A](docs/screenshots/color_80mb.png) | ![NWB-225A windows](docs/screenshots/color_windows.png) |
| NWB-225A, 256 colors | NWB-225A: xclock, xlogo and ico |
| ![NEWS-OS 4.1R](docs/screenshots/desk48.png) | ![NEWS-OS 5 console](docs/screenshots/newsos5_color_console.png) |
| NEWS-OS 4.1R: ico, xclock and the games | NEWS-OS 5.0.1U on the NWB-225A console |

![NEWS-OS 5.0.2U X on all three boards](docs/screenshots/three_screens.png)

NEWS-OS 5.0.2U X on all three boards: NWB-512, NWB-225A and NWB-251, composed from the frame memories and palettes

## Requirements

- DE10-Nano with an SDRAM module: 32 MB for 16 MB of main memory, 64 MB for up to 48 MB, 128 MB for 80 MB.
- USB keyboard and mouse.

## Installation

- Copy `releases/NWS3860_*.rbf` to `_Computer/`.
- Put `boot0.rom` to `boot3.rom` and the disk images in `games/NWS3860/`. The boot files load at core start.

No ROMs or operating system media are included.

### Boot files

`scripts/mkbootrom.py` makes them from your ROM dumps: zip files, directories or single files, in any order. It knows
each ROM by its contents.

    scripts/mkbootrom.py <ROM files, zips or directories> -o <directory>

| File | Size | Contents |
|---|---|---|
| `boot0.rom` | 64 KB | monitor EPROM, required |
| `boot1.rom` | 256 | ID ROM, required |
| `boot2.rom` | 256 KB | NWB-512 kanji ROM, both chips interleaved |
| `boot3.rom` | 1 MB | NWB-225A font ROM |

The machine stays in reset until `boot0.rom` and `boot1.rom` are in. From these dumps:

| File | Size | CRC32 | SHA1 | Contents |
|---|---|---|---|---|
| `mpu_10__ver.1.6__1990_sony.ic159` | 65,536 | `542e21b8` | `631dca1f3446761973073f5c32c1a0aeba538c2c` | monitor EPROM |
| `idrom.bin` | 256 | `a2b9e968` | `09c7d253c7ed0b368c49f4b60bfe5ca76acd7cc3` | ID ROM |
| `hn62301ap-aa1.ic128` | 131,072 | `3eaa0dbc` | `9c4e66cc122fd60963f51649c945cdfc39f230eb` | NWB-512 kanji ROM, D15-D8 |
| `hn62301ap-aa2.ic127` | 131,072 | `b8705af7` | `915333f082ecbfee512f1166fc38d9dd29dcaf26` | NWB-512 kanji ROM, D7-D0 |
| `051_aa.ic109` | 524,288 | `1411cbcb` | `793394cd3919034f85bfb015d6d3c504f83b6626` | NWS-3260 font ROM, for the NWB-225A |
| `052_aa.ic110` | 524,288 | `df0f39da` | `076881da022a3fe6731de0ead217285293c25dc7` | NWS-3260 font ROM, for the NWB-225A |

- The EPROM and the ID ROM are required. With them alone the serial console works, and the boards show no text:
  `boot2.rom` and `boot3.rom` are then not written.
- Without the NWB-512's kanji ROM, the NWS-1580's takes its place; some glyphs differ.

  | File | Size | CRC32 | SHA1 |
  |---|---|---|---|
  | `aa1.ic14` | 131,072 | `db274954` | `4bc9b8a862ce9bdbf43c70f84921253876e21e58` |
  | `aa2.ic15` | 131,072 | `0d7686c7` | `b0be18166b4690518e6a11ea194cc1c7a1ea6347` |

- A third stand-in for the kanji ROM is made from the two NWS-3260 font ROMs:

      tools/mkfont.py <directory with 051_aa.ic109 and 052_aa.ic110> krom.bin


## Starting

Mount a disk at SCSI 0 and type `bo` at the monitor's `NEWS>`. With Automatic boot On, Reset boots by itself.

NEWS-OS 5 is installed from Sony's tapes on the core: [docs/NEWSOS5.md](docs/NEWSOS5.md).

## Media

| OSD | Files | |
|---|---|---|
| SCSI 0 disk | IMG, HDA, RAW | raw hard disk image, 512-byte blocks |
| SCSI 4 MO disk | IMG, RAW, DSK | raw magneto-optical disk image |
| SCSI 6 CD-ROM | CUE, ISO, CHD | Sony CDU-541; audio tracks play through the core's sound |
| SCSI 5 tape | TAP | Archive VIPER 150 (QIC-150), SIMH format, written in place |
| Floppy disk | IMG, IMA, DSK | raw 1.44 MB or 720 KB image |

- A tape image never grows. Make a blank one at its full size, 150 MB for a QIC-150 cartridge:
  `python3 -I tools/mktape.py 150 blank.tap`. Copy it so that it stays full-size, not sparse. A read-only file is
  write protected.
- Changing or ejecting a hard disk image after the machine has used it halts the machine until Reset, so no writes reach
  either image. OSD Disk swap guard Off allows swaps, as on real hardware.
- A disk request still pending when an image is changed is dropped: the command fails, and neither image gets it.
- A read that the SD card cannot serve gives the guest a medium error naming the first block of the failed read.

## OSD

The main page has the memory, the media, the ID ROM and the network; `System`, `DIP switches` and `Audio & Video` are
pages of their own.

| Main page | |
|---|---|
| Memory | 16, 32, 48 or 80 MB, as far as the module allows |
| SCSI 0 disk ... Floppy disk | the media |
| ID ROM | a 256-byte ID ROM in place of `boot1.rom`'s, kept for the next core loads; loading it resets the machine. Backspace in its file list clears it: `boot1.rom` again from the next core load. `tools/mkidrom.py` makes one with another serial number |
| Network interface | Off, eth0, eth1, wlan0, tap0 or macvlan |
| Reset | reads "Apply and reset" while a setting that is taken at reset differs from the running machine's. Choosing the old value again clears it |

| System | |
|---|---|
| Console | where the monitor and NEWS-OS talk. Autoselect (default): the first display found; Display: the NWB-512 if fitted, else the NWB-225A; Serial port. The NWB-251 alone has no console: serial |
| CPU speed | R3000: 20 MHz as the original, 25, 33, 40 or 50 MHz |
| I/O processor | 68030: 20 MHz as the original, or 25; from the next reset |
| Disk swap guard | On: a hard disk image changed or ejected after use stops the machine until Reset ("Disk changed: Reset to continue"). Off: swaps as on real hardware |

| DIP switches | |
|---|---|
| 4 Boot device, 5 Automatic boot | the machine's own switches. Automatic boot Off stops at the monitor's `NEWS>` |
| 6 Diagnostic mode | the machine's switch |

| Audio & Video | |
|---|---|
| Boards | the boards fitted: NWB-512 (default), NWB-225A, NWB-251, any two, or all three. At reset |
| HDMI shows | one of the boards fitted; with both color boards also Side by side, 2560 x 1024. Hidden with one board |
| VGA shows | Auto (default): the board not on HDMI, the NWB-251 with Side by side; or any board fitted, also the one on HDMI. Hidden with one board, and with all three: the NWB-512 |
| Mono rotate | the NWB-512's picture turned a quarter, 1024 x 816, for a monitor on its side. 90 CW suits one turned anticlockwise |
| VGA timing | NWB-512 on analog. Native: the board's own signal, 63.9 kHz, 59.97 Hz. VESA 1280x1024: the standard 108 MHz mode, 64.0 kHz, 60.02 Hz, the picture in the middle |
| Aspect ratio | Original: square pixels; Full Screen; two custom ratios |
| Scale | Normal (default); V-Integer: 1:1 on 1080 lines; narrower or wider HV-Integer |
| Border | HDMI at Aspect ratio Original. Off: the picture alone. On: the board's porches round it, as a CRT shows the raster. Extended: the picture at the largest of 2, 3/2, 5/4 or 1 that fits, with the porches |
| CD audio volume | 0 to -18 dB after the drive's own |

- Mono rotate is greyed while neither output shows the NWB-512.
- VGA timing is greyed unless analog shows the NWB-512.
- Border is greyed unless Aspect ratio is Original, and with Side by side.

Console, Memory, the DIP switches, the boards fitted and the 68030's speed change at the next reset; all other settings
while running. Settings saved by an earlier version are not loaded.

## Video

- Boards is taken at reset; NEWS-OS finds every board fitted. HDMI shows and VGA shows change while it runs, so one
  monitor can show any board.
- With all three, analog always shows the NWB-512; HDMI shows any board, or the color boards side by side.
- NWB-225A+251 is experimental. Sony never fitted this pair: the NWB-251 sits in slot 7 and hides 128 bytes of the
  NWB-225A's font ROM, and has no font window.
- Analog has the board's own signal. HDMI shows another board through the scaler, or scales the analog picture when
  both show one board. Keep `vga_scaler=0` in MiSTer.ini, or analog shows the scaler's picture too.
- Side by side is 1:1 on a 2560-wide display. For a 2560x1080 monitor at 60 Hz, standard CVT reduced blanking
  (181.25 MHz, above the HDMI transmitter's 165 MHz rating):
  `video_mode=2560,48,32,80,1080,3,10,18,181250,+hsync,-vsync`, under an `[NWS3860]` section of MiSTer.ini so
  other cores keep their mode. Smaller displays get it scaled down.
- `direct_video=1` is experimental. HDMI and analog then both show the board HDMI shows names; VGA shows and Border
  have no effect. Side by side shows the NWB-225A, and all three the NWB-512.
- Mono rotate applies wherever the NWB-512 is shown.
- The NWB-512 runs at 70.7 MHz, 1106 x 1066, 63.9 kHz, 59.97 Hz. The NWB-225A runs at 86.748 MHz, 1360 x 1056,
  63.8 kHz, 60.4 Hz, with short horizontal blanking.
- Downscaling to a smaller display is nearest-neighbour.

## Keyboard and mouse

Each PC key (grey, US layout) presses the NEWS key in black, the NWP-411's key closest in meaning. Blank keys have none.

![PC keyboard to NEWS keyboard](docs/img/keymap-news.png)

The USB mouse is the NEWS mouse.

## Serial console

MiSTer's UART, `/dev/ttyS1` on its Linux side, with UART mode "None" in the OSD's system page. 9600 baud, 8N1:

    stty -F /dev/ttyS1 9600 cs8 -parenb -cstopb raw -echo clocal -crtscts

## Sound

The built-in audio interface plays PCM and ADPCM (`/dev/sb0`), the beep sounds on the keyboard bell, and the CD-ROM
drive's audio is mixed in.

## Network

The LANCE (`en0`) reaches Linux through a frame ring in DDR3.

- eth0, eth1 and macvlan reach the LAN but not the MiSTer itself; tap0 reaches the MiSTer alone, once tap0 has an
  address on the MiSTer; wlan0 passes only frames for the adapter's own address.
- The station address, 08:00:46:12:34:56, comes from the ID ROM: two such machines on one LAN break each other's
  connections. It is twelve nibbles, high first, in the low halves of bytes 10-1B of `boot1.rom`.

NEWS-OS has no security fixes, and its telnet and ftp send passwords in clear: use a trusted network.

## Limitations

- The ID ROM is not a real machine's: its serial number and station address are stand-ins.
- The NWB-251's board ROM is the core's own, with no module for the monitor.
- The X server of NEWS-OS 5.0.1U drives only the NWB-251; 5.0.2U's drives all three boards.
- Recording on the audio interface gives silence.
- The 68030 has no 68882: F-line instructions trap.
- There is no parity memory: parity errors never occur.

## Framework changes

`sys/` is Template_MiSTer's (SYS_VERSION) with these changes only, for the two color boards side by side on HDMI:

- `sys_top.v`: the scaler's line is 2560 pixels (`OHRES`), not 2304, so that a 2560-wide picture is not folded.
- `ascal.vhd`, `emu_ports.vh`, `sys_top.v`: the core's palette has 512 entries (`FB_PAL_ADDR` 9 bits); source
  columns 1280 and up take 256-511, so each color board keeps its own Bt458's colors.

## Building

Quartus 17.0.2, project `NWS3860.qpf`. `scripts/build.sh` builds in Docker, checks the memories, timing and clocks,
and writes `output_files/NWS3860.rbf`. How the core works: [docs/THEORY.md](docs/THEORY.md).

## Credits

- 68030: AP68030 by Adam Polkosnik, from Falcon_MiSTer.
- R3000A, R3010A, LANCE, SCC wrapper, DDR3 arbiter and disk path: from DECStation_MiSTer.
- Z8030 SCC channel: k8000.
- SDRAM controller: Sorgelig, with parts from the hamsterworks Simple SDRAM Controller and burst reading by furrtek,
  from NeoGeo_MiSTer.
- The R3000 pipeline's structure follows PSX_MiSTer's CPU by Robert Peip.
- CPU random tests: generators ported from the aoR3000 tester by Aleksander Osman.
- The CPU tests' reference model follows MAME's mips1.cpp by Aaron Giles and Patrick Mackinlay.
- Berkeley SoftFloat 3e by John R. Hauser and GXemul by Anders Gavare are fetched for the CPU tests.
- The MiSTer framework: Template_MiSTer.

Origins and commits of every copied file: [MANIFEST](MANIFEST).

## License

GPL-3.0-or-later; see LICENSE. Copied files keep their own licenses, listed in MANIFEST.

## AI disclosure

This core was developed with AI assistance (Claude, by Anthropic) for writing and reviewing the RTL, simulation benches
and documentation, analysing the original software and running the hardware tests. Hardware results were checked on a
real DE10-Nano.
