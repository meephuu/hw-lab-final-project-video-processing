// =============================================================================
// frame_buffer.v  --  Dual-Port BRAM Frame Buffer
// Target : Basys 3 (Artix-7)
//
// PURPOSE
// -------
// Stores one 320x240 frame of 12-bit RGB444 pixels.  Acts as the boundary
// between two unrelated clock domains:
//   • Write side : pixel_capture, clocked by cam_pclk (~12 MHz)
//   • Read  side : vga_sync     , clocked by clk_25m  (25  MHz)
//
// MEMORY BUDGET
// -------------
//   320 x 240 x 12 bits = 921,600 bits  (~900 Kbits)
//   Basys3 (xc7a35t) has ~1,800 Kbits of BRAM  →  fits with room to spare.
//   We declare 131,072 (2^17) entries because BRAMs are inferred as power-of-2
//   sized; only the first 76,800 are ever addressed.
//
// PORT A  (WRITE)  --  cam_pclk domain
// ------------------------------------
//   Driven by pixel_capture.v.
//   17-bit address (2^17 = 131,072 ≥ 76,800).
//
// PORT B  (READ)   --  clk_25m domain
// -----------------------------------
//   Driven by the VGA controller via vga_sync col_addr / row_addr.
//   Output is REGISTERED, so the data appears 1 clock AFTER the address.
//   The top-level compensates by delaying hsync/vsync/active by 1 clock.
//
// CLOCK-DOMAIN-CROSSING (CDC) NOTES
// ---------------------------------
// Xilinx simple dual-port BRAM with independent read/write clocks is safe
// here because:
//   • The write pointer advances entirely in the PCLK domain.
//   • The read  pointer advances entirely in the VGA  domain.
//   • There is no flag/handshake that crosses domains — both sides just
//     scan the buffer continuously.
//   • The camera writes a fresh frame every ~33 ms; the VGA reads a frame
//     every ~16.7 ms.  The worst-case visual artifact is a single torn row
//     when the read pointer overtakes the write pointer mid-frame, which is
//     not perceptible at 30 fps on a CRT/LCD.
//
// VIVADO INFERENCE
// ----------------
// This RTL style (two always blocks, independent clocks, separate enables,
// single-cycle read latency) is reliably inferred as RAMB36E1 by Vivado.
// The (* ram_style = "block" *) attribute forces BRAM (not distributed RAM).
// No XPM macro needed.
// =============================================================================

module frame_buffer (
    // ── Write port (cam_pclk domain) ──────────────────────────────────
    input wire        wr_clk,   // cam_pclk  (~12 MHz)
    input wire        wr_en,    // 1 = write wr_data into mem[wr_addr]
    input wire [16:0] wr_addr,  // 0 .. 76799  (= 320*240 - 1)
    input wire [11:0] wr_data,  // 12-bit RGB444 pixel to write

    // ── Read port (clk_25m domain) ────────────────────────────────────
    input  wire        rd_clk,   // clk_25m   (25 MHz)
    input  wire        rd_en,    // 1 = drive rd_data with mem[rd_addr]
    input  wire [16:0] rd_addr,  // 0 .. 76799
    output reg  [11:0] rd_data   // registered (1-cycle latency)
);

    // -------------------------------------------------------------------------
    // The actual storage: 131,072 locations × 12 bits.
    // The "ram_style" synthesis attribute tells Vivado to map this to
    // a block RAM rather than to LUT-based distributed memory.
    // -------------------------------------------------------------------------
    (* ram_style = "block" *)
    reg [11:0] mem[0:131071];

    // ── Write port ─────────────────────────────────────────────────────────
    // Synchronous write on the rising edge of wr_clk.
    always @(posedge wr_clk) begin
        if (wr_en) mem[wr_addr] <= wr_data;
    end

    // ── Read port (registered output) ──────────────────────────────────────
    // Synchronous read with a 1-cycle latency: applying rd_addr in cycle N
    // results in mem[rd_addr] appearing on rd_data in cycle N+1.
    // This registered output is what gets the design inferred as a block RAM
    // with the fast "REGISTERED" output mode, and gives the synthesis tool
    // enough setup-time margin to meet timing in the 25 MHz domain.
    always @(posedge rd_clk) begin
        if (rd_en) rd_data <= mem[rd_addr];
    end

endmodule
