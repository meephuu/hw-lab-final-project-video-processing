// =============================================================================
// pixel_capture.v  --  OV7670 Pixel Capture  (PCLK clock domain)
// Target : Basys 3 (Artix-7)
//
// PURPOSE
// -------
// Receives the raw pixel stream coming out of the OV7670 camera and writes
// each pixel into the dual-port frame buffer (frame_buffer.v).
// All logic in this module runs on cam_pclk (~12 MHz when the camera is
// configured for QVGA 320x240 with DCW scaling and a 25 MHz XCLK input).
//
// HOW THE OV7670 STREAMS DATA
// ---------------------------
// Per the OV7670 datasheet (RGB565 mode), the pixel data appears on the 8-bit
// D[7:0] bus across TWO consecutive PCLK cycles per pixel:
//
//      Byte A (1st PCLK)        Byte B (2nd PCLK)
//      ┌─────────────────┐      ┌─────────────────┐
//      │ R[4:0] | G[5:3] │      │ G[2:0] | B[4:0] │
//      └─────────────────┘      └─────────────────┘
//
// So a single RGB565 pixel = {byte_a[7:3], byte_a[2:0], byte_b[7:5], byte_b[4:0]}
//                            =   R[4:0]    +  G[5:0]   +  B[4:0]   = 16 bits.
//
// FRAME / LINE STRUCTURE
// ----------------------
//   VSYNC : pulses HIGH between frames.
//           Falling edge of VSYNC = start of a new frame.
//   HREF  : HIGH while pixel data is valid on D[7:0].
//           Rising edge of HREF = start of a new line.
//
// CAPTURING TO RGB444 (12 bits per pixel)
// ---------------------------------------
// The frame buffer stores 12-bit RGB444 to save BRAM.  We drop the 1 LSB of
// each colour channel from the RGB565 stream:
//   R4444 = R565[4:1]    (top 4 bits of the 5-bit red)
//   G4444 = G565[5:2]    (top 4 bits of the 6-bit green)
//   B4444 = B565[4:1]    (top 4 bits of the 5-bit blue)
//
// CLOCK DOMAIN NOTES
// ------------------
// VSYNC, HREF and D[7:0] are all driven by the camera in its own PCLK domain,
// so technically they are already synchronous with cam_pclk.  We still register
// VSYNC/HREF twice for edge detection.  The data bus is delayed by one PCLK
// (cam_d_r) so that its timing matches the registered HREF (href_r) used as
// our "data valid" gate — this prevents capturing a stale byte on the first
// PCLK edge after HREF rises.
//
// We sample everything on the NEGEDGE of PCLK. The OV7670 changes its outputs
// on the rising edge, so the falling edge gives us the maximum setup-time
// margin and avoids capturing data while the pins are still transitioning.
// =============================================================================

module pixel_capture (
    // ── Camera-side inputs (PCLK domain) ────────────────────────────────────
    input wire       cam_pclk,   // pixel clock from camera (~12 MHz)
    input wire       cam_vsync,  // vertical sync   (HIGH between frames)
    input wire       cam_href,   // horizontal ref  (HIGH during a valid line)
    input wire [7:0] cam_d,      // 8-bit pixel data bus from camera
    input wire       cam_ready,  // gate from cam_ctrl: HIGH once SCCB init is done

    // ── Frame-buffer write port (driven from this module) ────────────────────
    output reg        bram_we,     // write enable, pulses for 1 PCLK per pixel
    output reg [16:0] bram_waddr,  // linear address = row*320 + col, range 0..76799
    output reg [11:0] bram_wdata,  // 12-bit RGB444 pixel to write

    // ── Debug taps (optional, not used in final build) ─────────────────────
    output wire [8:0] dbg_col,  // current column counter (0..319)
    output wire [7:0] dbg_row   // current row    counter (0..239)
);

    // -------------------------------------------------------------------------
    // Input synchronisers and 1-clock data delay
    // -------------------------------------------------------------------------
    // vsync_r/vsync_rr  -- 2-stage pipeline of cam_vsync for falling-edge detect
    // href_r /href_rr   -- 2-stage pipeline of cam_href  for rising-edge detect
    // cam_d_r           -- 1-clock delay of the data bus so that it lines up
    //                       in time with href_r (which is what we gate on).
    //
    // Sampling on negedge cam_pclk gives the data bus a full half-period of
    // settling time before we latch it, which is the safer choice on a long
    // Pmod cable where transition edges can ring.
    // -------------------------------------------------------------------------
    reg vsync_r, vsync_rr;
    reg href_r, href_rr;
    reg [7:0] cam_d_r;  // delay cam_d by 1 PCLK so it aligns with href_r

    always @(negedge cam_pclk) begin
        vsync_r  <= cam_vsync;
        vsync_rr <= vsync_r;
        href_r   <= cam_href;
        href_rr  <= href_r;
        cam_d_r  <= cam_d;  // pipeline data with href
    end

    // ── Edge-detect signals ──────────────────────────────────────────────────
    // vsync_fall: 1-cycle pulse on the falling edge of VSYNC = new frame start.
    // href_rise : 1-cycle pulse on the rising  edge of HREF  = new line  start.
    wire       vsync_fall = vsync_rr & ~vsync_r;
    wire       href_rise = href_r & ~href_rr;

    // -------------------------------------------------------------------------
    // Pixel-position counters and byte assembler
    // -------------------------------------------------------------------------
    // col       : current column within the line (0..319)
    // row       : current row    within the frame (0..239)
    // byte_sel  : 0 = waiting for byte A (R+G high), 1 = waiting for byte B
    // byte_a    : latched first byte of the current pixel
    // -------------------------------------------------------------------------
    reg  [8:0] col;
    reg  [7:0] row;
    reg        byte_sel;
    reg  [7:0] byte_a;

    // Debug taps mirror the live counters
    assign dbg_col = col;
    assign dbg_row = row;

    // -------------------------------------------------------------------------
    // Main capture FSM-like always block
    //
    // Priority order each PCLK edge:
    //   1. Frame start  (vsync_fall) -- reset row/col/byte_sel
    //   2. Line  start  (href_rise)  -- reset col/byte_sel, advance row
    //   3. Active pixel data (href_r==1) -- assemble & write a pixel every
    //      two PCLK cycles
    // -------------------------------------------------------------------------
    always @(negedge cam_pclk) begin
        // Default: do NOT write the BRAM this cycle.  Will be overridden below
        // for one PCLK each time a full RGB565 pixel has been assembled.
        bram_we <= 1'b0;

        if (vsync_fall) begin
            // ── New frame ─── clear counters back to top-left
            row      <= 8'd0;
            col      <= 9'd0;
            byte_sel <= 1'b0;
        end else if (href_rise) begin
            // ── New line ─── reset column, advance to next row.
            // We clamp at row 239 so any extra lines coming out of the camera
            // (in case scaler timing produces a couple of extras) do not
            // overflow the buffer.
            col      <= 9'd0;
            byte_sel <= 1'b0;
            if (row < 8'd239) row <= row + 1;
        end else if (cam_ready && href_r) begin
            // ── Active line, pixel data on cam_d_r is valid ──
            if (byte_sel == 1'b0) begin
                // First byte of the pixel pair: hold it in byte_a.
                byte_a   <= cam_d_r;
                byte_sel <= 1'b1;
            end else begin
                // Second byte arrived.  We now have a full RGB565 pixel:
                //   byte_a  = {R4 R3 R2 R1 R0, G5 G4 G3}
                //   cam_d_r = {G2 G1 G0, B4 B3 B2 B1 B0}
                // Pack into RGB444 by taking the top 4 bits of each channel:
                //   R[3:0] = byte_a[7:4]
                //   G[3:0] = {byte_a[2:0], cam_d_r[7]}    // high 3 + high 1 of green
                //   B[3:0] = cam_d_r[4:1]
                bram_wdata <= {
                    byte_a[7:4],  // R[3:0]
                    byte_a[2:0],
                    cam_d_r[7],  // G[3:0]
                    cam_d_r[4:1]
                };  // B[3:0]

                // Compute the linear write address and pulse write-enable,
                // but only while inside the active 320x240 area.
                if (col < 9'd320 && row < 8'd240) begin
                    bram_waddr <= ({9'd0, row} * 17'd320) + {8'd0, col};
                    bram_we    <= 1'b1;
                end

                byte_sel <= 1'b0;  // back to byte-A state
                if (col < 9'd319) col <= col + 1;  // advance column
            end
        end
    end

endmodule
