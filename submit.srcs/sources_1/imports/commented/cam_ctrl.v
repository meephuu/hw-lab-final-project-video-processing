// =============================================================================
// cam_ctrl.v  --  Camera Control Top  (SCCB master + OV7670 init sequencer)
// Target : Basys 3 (Artix-7), 100 MHz system clock
//
// PURPOSE
// -------
// Thin wrapper that instantiates and connects the two sub-modules that
// configure the OV7670 over its SCCB (I²C-style) interface:
//
//     ┌──────────────┐   sccb_start/addr/reg/data    ┌──────────────┐
//     │              │ ─────────────────────────────▶│              │
//     │  ov7670_init │                                │  sccb_master │
//     │  (FSM that   │ ◀─────────────────────────────│  (low-level  │
//     │   walks ROM) │       sccb_done/busy           │  bit-banger) │
//     └──────────────┘                                └──────────────┘
//                                                            │
//                                                            ▼
//                                                       sio_c / sio_d
//
// OUTPUT PINS
// -----------
//   cam_rst_n  → OV7670 RESET#  (active-low hardware reset)
//   cam_pwdn   → OV7670 PWDN    (active-high power-down; kept low)
//   sio_c      → OV7670 SIO_C   (SCCB clock)
//   sio_d      → OV7670 SIO_D   (SCCB data)
//
// STATUS
// ------
//   cam_init_done : goes HIGH (and stays HIGH) once every ROM entry has
//                   been written and the AEC/AWB settling delay has
//                   elapsed.  pixel_capture is gated on this signal.
// =============================================================================

module cam_ctrl (
    input wire clk,  // 100 MHz system clock
    input wire rst,  // synchronous reset, active high

    // ── OV7670 hardware control pins ────────────────────────────────────
    output wire cam_rst_n,
    output wire cam_pwdn,

    // ── SCCB bus ────────────────────────────────────────────────────────
    output wire sio_c,
    output wire sio_d,

    // ── Status ──────────────────────────────────────────────────────────
    output wire cam_init_done  // HIGH once the camera is configured & settled
);

    // -------------------------------------------------------------------------
    // Internal handshake bus between the init FSM and the SCCB master.
    // The init FSM raises sccb_start for one clock with the address / register
    // / data fields valid; the master responds with sccb_busy = 1 while
    // shifting bits, then pulses sccb_done for one clock at the end.
    // -------------------------------------------------------------------------
    wire       sccb_start;  // 1-clock pulse: kick off a write
    wire [7:0] sccb_addr;  // slave ID (0x42 for OV7670 write)
    wire [7:0] sccb_reg;  // register sub-address
    wire [7:0] sccb_data;  // data byte
    wire       sccb_done;  // 1-clock pulse: transaction finished
    wire       sccb_busy;  // HIGH while shifting bits on the bus

    // -------------------------------------------------------------------------
    // Low-level SCCB master: handles the bit-banging of the 3-phase write
    // cycle (slave ID  →  sub-address  →  data byte) at ~200 kHz.
    // -------------------------------------------------------------------------
    sccb_master #(
        .CLK_FREQ (100_000_000),  // 100 MHz system clock
        .SCCB_FREQ(200_000)       // 200 kHz SCCB clock (max spec = 400 kHz)
    ) u_sccb (
        .clk    (clk),
        .rst    (rst),
        .start_i(sccb_start),
        .addr_i (sccb_addr),
        .reg_i  (sccb_reg),
        .data_i (sccb_data),
        .done_o (sccb_done),
        .busy_o (sccb_busy),
        .sio_c  (sio_c),
        .sio_d  (sio_d)
    );

    // -------------------------------------------------------------------------
    // High-level init sequencer: walks through a hard-coded ROM of register
    // writes (CLKRC, COM7, WoI, scaling, colour matrix, AWB, …) and times
    // the hardware reset and post-init settling.
    // -------------------------------------------------------------------------
    ov7670_init u_init (
        .clk       (clk),
        .rst       (rst),
        .cam_rst_n (cam_rst_n),
        .cam_pwdn  (cam_pwdn),
        .sccb_start(sccb_start),
        .sccb_addr (sccb_addr),
        .sccb_reg  (sccb_reg),
        .sccb_data (sccb_data),
        .sccb_done (sccb_done),
        .sccb_busy (sccb_busy),
        .done_o    (cam_init_done)
    );

endmodule
