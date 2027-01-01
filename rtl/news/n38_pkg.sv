// SPDX-License-Identifier: GPL-3.0-or-later
// Origin: NWS3860_MiSTer.
// Devices on the I/O processor's bus, in the order of the d_sel bits, and
// the memory map behind the SDRAM port.
`default_nettype none

package n38_pkg;
  localparam int D_PLAT  = 0;    // platform registers
  localparam int D_FDC   = 1;    // N82077; d_addr[8] is its DMA port
  localparam int D_SCSI0 = 2;
  localparam int D_SCSI1 = 3;
  localparam int D_HID   = 4;
  localparam int D_SCC   = 5;    // d_addr[2] reads the interrupt vector
  localparam int D_RTC   = 6;
  localparam int D_LRAM  = 7;    // 16 bits
  localparam int D_LANCE = 8;    // 16 bits
  localparam int D_DMA0  = 9;
  localparam int D_DMA1  = 10;
  localparam int D_IDROM = 11;
  localparam int D_SLOT  = 12;   // 16 bits, the expansion slot's frame buffer
  localparam int D_SOUND = 13;
  localparam int ND      = 14;
  localparam logic [ND-1:0] D_WIDE = (ND'(1) << D_LRAM) | (ND'(1) << D_LANCE) |
                                     (ND'(1) << D_SLOT);

  // byte addresses on the memory port
  localparam logic [26:0] M_EPROM  = 27'h7C00000;   // 64 KB
  localparam logic [26:0] M_IOPRAM = 27'h7D00000;   // 256 KB
endpackage
`default_nettype wire
