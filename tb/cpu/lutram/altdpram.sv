// altdpram as ce_lutram sets it up: write registered, read asynchronous. A
// word is undefined while it is written: with +ce_lutram_garbage it is random
// for one clock after each write. Any other setting stops the run.
`default_nettype none
module altdpram #(
  parameter intended_device_family = "", lpm_type = "", ram_block_type = "",
  parameter int width = 1, widthad = 1, numwords = 0, width_byteena = 0,
  parameter indata_reg = "", indata_aclr = "ON", wraddress_reg = "", wraddress_aclr = "ON",
            wrcontrol_reg = "", wrcontrol_aclr = "ON", rdaddress_reg = "", rdaddress_aclr = "ON",
            rdcontrol_reg = "", rdcontrol_aclr = "ON", outdata_reg = "", outdata_aclr = "ON",
            read_during_write_mode_mixed_ports = ""
) (
  input  logic               inclock,
  input  logic               inclocken,
  input  logic               wren,
  input  logic [widthad-1:0] wraddress,
  input  logic [width-1:0]   data,
  input  logic [widthad-1:0] rdaddress,
  output logic [width-1:0]   q
);
  logic [width-1:0]   mem [numwords];
  logic [width-1:0]   x;
  logic [widthad-1:0] a;
  logic               v, garbage;
  initial begin
    if (intended_device_family != "Cyclone V" || ram_block_type != "MLAB" || numwords != 2**widthad || width_byteena != 1 ||
        indata_reg != "INCLOCK" || wraddress_reg != "INCLOCK" || wrcontrol_reg != "INCLOCK" ||
        rdaddress_reg != "UNREGISTERED" || rdcontrol_reg != "UNREGISTERED" || outdata_reg != "UNREGISTERED" ||
        indata_aclr != "OFF" || wraddress_aclr != "OFF" || wrcontrol_aclr != "OFF" ||
        rdaddress_aclr != "OFF" || rdcontrol_aclr != "OFF" || outdata_aclr != "OFF" ||
        read_during_write_mode_mixed_ports != "DONT_CARE") $fatal(1, "altdpram: setting not modelled");
    foreach (mem[i]) mem[i] = '0;
    v = 1'b0;
    garbage = $test$plusargs("ce_lutram_garbage") != 0;
  end
  always @(posedge inclock) begin
    if (inclocken && wren) mem[wraddress] <= data;
    v <= garbage && inclocken && wren;
    a <= wraddress;
    x <= width'({(width + 31) / 32{$urandom}});
  end
  assign q = v && a == rdaddress ? x : mem[rdaddress];
endmodule
`default_nettype wire
