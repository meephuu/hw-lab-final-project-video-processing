// =============================================================================
// sccb_master.v  --  SCCB (I²C-like) Master Controller
// Target : Basys 3 (Artix-7), 100 MHz system clock
//
// PURPOSE
// -------
// Bit-bangs the OmniVision SCCB 2-wire protocol (SIO_C / SIO_D) as described
// in the SCCB Application Note v2.2 and the OV7670 datasheet.  Only the
// 3-phase WRITE transaction is implemented — that is the only one we need
// to configure the camera registers.
//
// KEY PROTOCOL FACTS  (from datasheets)
// -------------------------------------
//   SIO_C max frequency :  400 kHz   → period   ≥ 2.5 µs
//   tLOW  (SCL low)     : ≥ 1.3 µs
//   tHIGH (SCL high)    : ≥ 0.6 µs
//   tHD:STA / tSU:STA   : ≥ 0.6 µs   (START hold / setup)
//   tSU:STO              : ≥ 0.6 µs   (STOP  setup)
//   tBUF  (idle gap)     : ≥ 1.3 µs
//
// CLOCK DIVIDER PLAN
// ------------------
// System clock = 100 MHz  (10 ns/cycle)
// SCCB    clock =   200 kHz (well inside the 400 kHz max)
//   QUARTER_PERIOD = 100,000,000 / (200,000 * 4) = 125 system cycles
//   → each SCCB bit = 4 * 125 = 500 cycles = 5 µs  (also satisfies tLOW/tHIGH)
//
// 3-PHASE WRITE TRANSACTION FORMAT
// --------------------------------
//   Phase 1 : 8-bit slave ID + 1 don't-care bit  (0x42 for OV7670 write)
//   Phase 2 : 8-bit register sub-address + 1 don't-care bit
//   Phase 3 : 8-bit data byte             + 1 don't-care bit
// → total 27 bits, MSB-first.  Wrapped between a START and STOP condition.
//
// USAGE  (handshake with ov7670_init)
// -----------------------------------
//   1. Caller drives addr_i / reg_i / data_i and pulses start_i HIGH for
//      exactly one system clock.
//   2. busy_o stays HIGH while the bus transaction is in progress.
//   3. done_o pulses HIGH for one system clock when the transaction has
//      fully completed (including the post-stop idle gap).
//   4. Caller can issue the next transaction any cycle after done_o.
//
// SIO_D DRIVE STYLE  (push-pull vs open-drain)
// --------------------------------------------
// SIO_D is implemented as a push-pull output (not open-drain) because the
// Basys3 OV7670 breakout boards we use include the required pull-up resistor
// and the FPGA output driver is strong enough.  On a bare camera module
// without a pull-up, change sio_d to a tri-state output (see the note at
// the very bottom of the file).
// =============================================================================

module sccb_master #(
    // ── Frequency parameters ─────────────────────────────────────────────
    // Override these if running on a different system clock.
    // QUARTER_PERIOD must come out to a small integer ≥ 1.
    parameter CLK_FREQ  = 100_000_000,
    parameter SCCB_FREQ = 200_000
) (
    input wire clk,  // 100 MHz system clock
    input wire rst,  // synchronous reset, active high

    // ── Transaction request ─────────────────────────────────────────────
    input wire       start_i,  // pulse HIGH for 1 clock to begin a write
    input wire [7:0] addr_i,   // slave ID  (0x42 for OV7670 write)
    input wire [7:0] reg_i,    // register sub-address
    input wire [7:0] data_i,   // data byte to write

    // ── Status ──────────────────────────────────────────────────────────
    output reg  done_o,  // 1-clock pulse: transaction finished
    output wire busy_o,  // HIGH while a transaction is in progress

    // ── SCCB bus ────────────────────────────────────────────────────────
    output reg sio_c,  // SIO_C clock output
    output reg sio_d   // SIO_D data  output (push-pull)
);

    // =========================================================================
    // 1.  Clock divider --  generates a phase tick every QUARTER_PERIOD cycles
    // =========================================================================
    // The protocol FSM advances by one "tick" four times per SCCB bit:
    //   tick 0 : SCL low  + new data on SDA
    //   tick 1 : SCL high (slave samples)
    //   tick 2 : SCL high (hold)
    //   tick 3 : SCL low  (end of bit)
    // =========================================================================
    localparam QUARTER_PERIOD = CLK_FREQ / (SCCB_FREQ * 4);  // = 125 @ 100MHz

    reg [$clog2(QUARTER_PERIOD)-1:0] clk_cnt;
    reg                              phase_tick;

    always @(posedge clk) begin
        if (rst) begin
            clk_cnt    <= 0;
            phase_tick <= 1'b0;
        end else if (clk_cnt == QUARTER_PERIOD - 1) begin
            clk_cnt    <= 0;
            phase_tick <= 1'b1;  // 1-cycle pulse every quarter SCCB period
        end else begin
            clk_cnt    <= clk_cnt + 1;
            phase_tick <= 1'b0;
        end
    end

    // =========================================================================
    // 2.  Protocol state machine
    //
    //   S_IDLE   : bus idle (both lines HIGH).  Wait for start_i.
    //   S_START  : emit START condition (SDA falls while SCL is HIGH).
    //   S_SEND   : shift out 27 data bits, MSB first, 4 ticks per bit.
    //   S_STOP   : emit STOP  condition (SDA rises while SCL is HIGH).
    //   S_GAP    : hold bus idle for tBUF before allowing next start.
    //   S_DONE   : pulse done_o for one clock, return to IDLE.
    //
    // shift_reg layout (27 bits sent MSB-first):
    //   { addr_i[7:0], 1'b1,        // phase 1 + don't-care
    //     reg_i [7:0], 1'b1,        // phase 2 + don't-care
    //     data_i[7:0], 1'b1 }       // phase 3 + don't-care
    // =========================================================================
    localparam [3:0]
        S_IDLE  = 4'd0,
        S_START = 4'd1,
        S_SEND  = 4'd2,
        S_STOP  = 4'd3,
        S_GAP   = 4'd4,
        S_DONE  = 4'd5;

    reg [ 3:0] state;
    reg [ 1:0] phase_cnt;  // 0..3 within each bit
    reg [ 4:0] bit_cnt;  // 0..26  (3 phases * 9 bits)
    reg [26:0] shift_reg;  // 27-bit shift-out register

    // Idle gap between transactions.  tBUF requires ≥ 1.3 µs = 130 cycles;
    // we use 200 cycles (= 2 µs) for safety margin.
    localparam GAP_CYCLES = 200;
    reg [7:0] gap_cnt;

    assign busy_o = (state != S_IDLE);

    always @(posedge clk) begin
        if (rst) begin
            state     <= S_IDLE;
            sio_c     <= 1'b1;  // bus idle HIGH
            sio_d     <= 1'b1;
            done_o    <= 1'b0;
            phase_cnt <= 2'd0;
            bit_cnt   <= 5'd0;
            shift_reg <= 27'h0;
            gap_cnt   <= 8'd0;
        end else begin
            done_o <= 1'b0;  // default: done_o pulses for 1 clock only

            case (state)

                // ────────────────────────────────────────────────────────
                // IDLE: hold the bus HIGH until a new transaction arrives.
                S_IDLE: begin
                    sio_c <= 1'b1;
                    sio_d <= 1'b1;
                    if (start_i) begin
                        // Latch the 27-bit payload, MSB sent first.
                        shift_reg <= {
                            addr_i,
                            1'b1,  // phase 1
                            reg_i,
                            1'b1,  // phase 2
                            data_i,
                            1'b1
                        };  // phase 3
                        phase_cnt <= 2'd0;
                        bit_cnt <= 5'd0;
                        state <= S_START;
                    end
                end

                // ────────────────────────────────────────────────────────
                // START condition: SIO_D goes LOW while SIO_C is HIGH.
                //   tick 0: SCL=1, SDA=1   (pre-charge / tPRC)
                //   tick 1: SCL=1, SDA=0   (start asserted)
                //   tick 2: SCL=0, SDA=0   (drop SCL, ready to send bits)
                S_START: begin
                    if (phase_tick) begin
                        phase_cnt <= phase_cnt + 1;
                        case (phase_cnt)
                            2'd0: begin
                                sio_c <= 1'b1;
                                sio_d <= 1'b1;
                            end
                            2'd1: begin
                                sio_c <= 1'b1;
                                sio_d <= 1'b0;
                            end
                            2'd2: begin
                                sio_c     <= 1'b0;
                                sio_d     <= 1'b0;
                                phase_cnt <= 2'd0;
                                state     <= S_SEND;
                            end
                            default: ;
                        endcase
                    end
                end

                // ────────────────────────────────────────────────────────
                // SEND: shift out 27 bits MSB-first, 4 ticks per bit.
                //   tick 0: SCL=0, drive MSB of shift_reg onto SDA
                //   tick 1: SCL=1   (slave samples this edge)
                //   tick 2: SCL=1   (hold time)
                //   tick 3: SCL=0   (left-shift; advance bit_cnt or finish)
                S_SEND: begin
                    if (phase_tick) begin
                        case (phase_cnt)
                            2'd0: begin
                                sio_c <= 1'b0;
                                sio_d <= shift_reg[26];  // MSB first
                            end
                            2'd1: sio_c <= 1'b1;  // rising edge
                            2'd2: sio_c <= 1'b1;  // hold
                            2'd3: begin
                                sio_c     <= 1'b0;
                                shift_reg <= {shift_reg[25:0], 1'b0};  // left shift
                                if (bit_cnt == 5'd26) begin
                                    // 27th bit just sent -- move on to STOP
                                    phase_cnt <= 2'd0;
                                    state     <= S_STOP;
                                end else begin
                                    bit_cnt <= bit_cnt + 1;
                                end
                            end
                        endcase
                        // Advance phase_cnt 0→1→2→3→0, but only if we are
                        // staying in S_SEND for the next bit.
                        if (phase_cnt != 2'd3) phase_cnt <= phase_cnt + 1;
                        else if (bit_cnt != 5'd26) phase_cnt <= 2'd0;
                    end
                end

                // ────────────────────────────────────────────────────────
                // STOP condition: SIO_D goes HIGH while SIO_C is HIGH.
                //   tick 0: SCL=0, SDA=0   (prepare)
                //   tick 1: SCL=1, SDA=0   (SCL rises first -- tSU:STO)
                //   tick 2: SCL=1, SDA=1   (stop asserted)
                S_STOP: begin
                    if (phase_tick) begin
                        phase_cnt <= phase_cnt + 1;
                        case (phase_cnt)
                            2'd0: begin
                                sio_c <= 1'b0;
                                sio_d <= 1'b0;
                            end
                            2'd1: begin
                                sio_c <= 1'b1;
                                sio_d <= 1'b0;
                            end
                            2'd2: begin
                                sio_c     <= 1'b1;
                                sio_d     <= 1'b1;
                                gap_cnt   <= 8'd0;
                                phase_cnt <= 2'd0;
                                state     <= S_GAP;
                            end
                            default: ;
                        endcase
                    end
                end

                // ────────────────────────────────────────────────────────
                // GAP: keep bus idle for tBUF before allowing the next start.
                // The counter increments once per phase_tick (= every
                // QUARTER_PERIOD system cycles), so the total wait is
                // GAP_CYCLES / QUARTER_PERIOD ticks ≈ 2 µs.
                S_GAP: begin
                    sio_c <= 1'b1;
                    sio_d <= 1'b1;
                    if (phase_tick) begin
                        if (gap_cnt == GAP_CYCLES / QUARTER_PERIOD) begin
                            state <= S_DONE;
                        end else begin
                            gap_cnt <= gap_cnt + 1;
                        end
                    end
                end

                // ────────────────────────────────────────────────────────
                // DONE: emit a 1-clock done_o pulse and return to IDLE.
                S_DONE: begin
                    done_o <= 1'b1;
                    state  <= S_IDLE;
                end

                default: state <= S_IDLE;

            endcase
        end
    end

endmodule

// =============================================================================
// NOTE: Open-drain SIO_D
// ----------------------
// If your camera module does NOT have a pull-up resistor on SIO_D, change the
// port declaration and drive logic as follows:
//
//   output wire sio_d   →   inout wire sio_d
//
// Replace the "output reg sio_d" with a tri-state output enable:
//   reg  sio_d_oe;                              // 1 = drive low, 0 = float
//   assign sio_d = sio_d_oe ? 1'b0 : 1'bz;
//
// Replace every  sio_d <= 1'b0   with   sio_d_oe <= 1'b1
// Replace every  sio_d <= 1'b1   with   sio_d_oe <= 1'b0
// =============================================================================
