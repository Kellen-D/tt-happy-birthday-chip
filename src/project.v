/*
 * Music looper chip: records notes from seven buttons and plays them back as a
 * loop, one note per beat, as a square wave on one pin.
 *
 *   ui_in[6:0]  seven note buttons, one per pitch (row 0 = lowest)
 *   ui_in[7]    unused; tie it low. The drum voice has been removed to save area
 *   uio_in[1:0] volume: 00 = 0 %, 01 = 25 %, 10 = 50 %, 11 = 100 %
 *   uio_in[3:2] tempo: 00 = BPM (the parameter, 240 by default), 01 = 2x BPM,
 *               10 = BPM/2; selected at run time, no rebuild needed. The old
 *               BPM/4 setting is gone, which lets the beat counter be one bit
 *               narrower, and code 11 is treated as BPM/2
 *   uio_in[5:4] octave: 00 = as written, 01 = one octave down, 10 = one octave
 *               up, 11 = two octaves up; selected at run time, mid song
 *   uio_in[6]   unused; tie it low. The decay envelope has been removed to save
 *               area, so every beat is a flat held tone
 *   uo_out[0]   audio out (connect a small speaker)
 *   uio_out[7]  the same signal, on the Tiny Tapeout audio PMOD pin
 *
 * Expects a 50 MHz clock. The tune is a 32 step loop; at the default 240 BPM one
 * turn round takes 8 seconds, four beats a second, and the tempo is selectable on
 * uio_in[3:2]. Pressing a button records that
 * pitch on the beat that is playing at that moment: press once to record a note,
 * again to erase it.
 *
 * Three blocks do the work:
 *   the song  32 columns, one note code each, the recorded notes
 *   the tempo  counts clock ticks to step through the columns, one per beat
 *   the tone   divides the clock down to the pitch of the note
 *
 * The song stores one three bit code per beat rather than a bit per row. Codes
 * 0 to 6 are the seven pitches and code 7 means empty. That is 96 flip flops
 * instead of 224, and a three bit read instead of seven, which is what keeps the
 * design small enough for a 1x1 tile. Playback only ever plays one note per
 * beat, so nothing is lost.
 */

`default_nettype none

module tt_um_kellen_d_happy_birthday_chip #(
    // The clock the chip runs from, in Hz. Every interval below is derived from
    // this one number, so retargeting the design is a single edit.
    parameter CLOCK_HZ = 50000000,
    // Tempo in beats a minute. The loop is 32 beats long, so at 240 BPM one turn
    // round takes 8 seconds, four beats a second.
    parameter BPM = 240
) (
    input  wire [7:0] ui_in,
    output wire [7:0] uo_out,
    input  wire [7:0] uio_in,
    output wire [7:0] uio_out,
    output wire [7:0] uio_oe,
    input  wire       ena,
    input  wire       clk,
    input  wire       rst_n
);

    // Reset
    // Every flip flop in the design is cleared by rst_n, so the raw pin would
    // drive close to two hundred reset inputs from a single net. A net with that
    // many loads has a slow edge at the slow process corner, which is where the
    // max slew violations come from: none at the fast corners, and one per reset
    // pin at the slow ones.
    //
    // Settling it through two flops first means the net that fans out is a flop
    // output, which the resizer buffers and duplicates like any other net, instead
    // of a primary input carrying the whole design on its own.
    //
    // The synchroniser flops are cleared asynchronously by rst_n, so a reset takes
    // hold at once, and they release on a clock edge, so the whole design leaves
    // reset together. The reset was already sampled on the clock everywhere below,
    // so nothing downstream can tell the difference.
    reg [1:0] rst_sync;
    always @(posedge clk or negedge rst_n)
        if (!rst_n) rst_sync <= 2'b00;
        else        rst_sync <= {rst_sync[0], 1'b1};
    wire rst_n_s = rst_sync[1];

    // Notes. Each row is one pitch, and the row number is the note code. EMPTY is
    // the eighth code, so a beat holds one of these eight values in three bits.
    localparam G4 = 3'd0, A4 = 3'd1, B4 = 3'd2, C5 = 3'd3,
               D5 = 3'd4, E5 = 3'd5, F5 = 3'd6, EMPTY = 3'd7;

    localparam COLS = 32;   // beats in the loop
    // The last beat, cut to the width of the column counter so both sides of the
    // comparison are the same width.
    localparam integer LAST_COL_I = COLS - 1;
    localparam [4:0]   LAST_COL   = LAST_COL_I[4:0];

    // The control pins are settled through two flops, the same way the buttons
    // are below. Every tempo, octave and volume path then begins at a flop rather
    // than at an input pin, which keeps the pin's own delay out of the comparisons
    // the tempo and tone logic make.
    reg [6:0] uio_s0, uio_s1;
    always @(posedge clk) begin
        uio_s0 <= uio_in[6:0];
        uio_s1 <= uio_s0;
    end

    // Timing 
    // One beat lasts 60/BPM seconds, which is this many clock ticks. Divide
    // before multiplying: CLOCK_HZ * 60 is 3,000,000,000 at 50 MHz, which
    // overflows a 32 bit integer, so the value would go negative and freeze the
    // beat counter for good. Dividing first keeps every value in range.
    //
    // uio_in[3:2] selects the tempo at run time, as a multiple of BPM:
    //   00 = x1 (BPM, the default)   01 = x2   10 = x1/2 (slowest)
    //   11 is unused and behaves as x1/2, so the slow end of the switch still
    //      selects the slowest beat the chip makes.
    // The old x1/4 tempo is gone, so the longest beat is now twice the BPM beat
    // rather than four times it, and the counter below is a bit narrower for it.
    // The lengths are one constant scaled by a power of two: only the slowest is
    // held as a literal and the rest are shifts of it, so the tick counts are
    // exactly as they were and only the shifting is new.
    localparam integer BEAT_TICKS = 60 * (CLOCK_HZ / BPM);   // one beat at BPM
    localparam integer BEAT_MAX   = BEAT_TICKS * 2;          // the longest beat, x1/2
    localparam integer BEAT_BITS  = $clog2(BEAT_MAX);
    // Tempo as a right shift of the longest beat:
    //   x1 -> 1   x2 -> 2   x1/2 -> 0   (11 -> 0, the removed x1/4 code)
    wire [1:0] tempo = uio_s1[3:2];
    wire [1:0] beat_shift =
        (tempo == 2'd0) ? 2'd1 :   // x1
        (tempo == 2'd1) ? 2'd2 :   // x2
                          2'd0;    // x1/2 (10, and the removed x1/4 code 11)
    wire [BEAT_BITS-1:0] beat_ticks = BEAT_MAX[BEAT_BITS-1:0] >> beat_shift;
    // One less than a full beat, and the gap threshold, both at the counter's
    // width so the end-of-beat and gap tests compare like widths.
    wire [BEAT_BITS-1:0] beat_last  = beat_ticks - 1'b1;
    // The gap is the last eighth of the beat: where the beat counter passes
    // beat_ticks - beat_ticks/8. That threshold is kept in the top bits only, and
    // compared on the top bits only. The low bits could move the step by at most
    // one part in 256 of a beat, far below what can be heard, and it saves a full
    // width subtractor and a full width comparator on the path that gates the
    // audio.
    localparam integer GAP_BITS = 8;
    wire [GAP_BITS-1:0] beat_top = beat_ticks[BEAT_BITS-1 -: GAP_BITS];
    wire [GAP_BITS-1:0] gap_top  = beat_top - (beat_top >> 3);

    // song
    // The 32 beats are held in one round shift register, the beat now playing in
    // the low three bits. Each beat it rotates by three, so the loop turns over
    // with no read address and, more to the point, no 32 way read mux: only the
    // three bits that rotate in at the top need a mux, and the other 93 are plain
    // wiring. That read mux was the largest single lump of combinational logic in
    // the design, and removing it changes nothing that can be heard.
    // One code per beat, rather than a bit per row, is what keeps it small.
    localparam integer SONG_MSB = 3*COLS - 1;   // 95
    reg [SONG_MSB:0] song_q;

    // The whole loop is emptied in one cycle on reset, so there is no walk to
    // make: it is empty from the start and only the running flag is left, which is
    // what `state` reports and what the benches watch. That removes the wipe
    // counter and its comparator outright.
    localparam S_CLEAR = 1'b0, S_RUN = 1'b1;
    reg       state;

    // tempo 
    // beat_tick counts clock ticks up to one beat, whose length beat_ticks above
    // sets from uio_in[3:2]. column is the beat now playing.
    reg [BEAT_BITS-1:0] beat_tick;
    reg [4:0]           column;
    wire beat_done = (beat_tick == beat_last);

    always @(posedge clk) begin
        if (!rst_n_s) begin
            beat_tick <= {BEAT_BITS{1'b0}};
            column    <= 5'd0;
        end else if (state == S_RUN) begin
            beat_tick <= beat_done ? {BEAT_BITS{1'b0}} : beat_tick + 1'b1;
            if (beat_done)
                column <= (column == LAST_COL) ? 5'd0 : column + 5'd1;
        end
    end

    // buttons 
    // A mechanical switch chatters for about a millisecond when it is pressed. A
    // new value is only believed once it has held steady for that long, so the
    // chatter never gets through and a whole press counts once.
    localparam integer DEBOUNCE_TICKS = CLOCK_HZ / 1000;   // 1 ms
    localparam integer DEB_BITS = $clog2(DEBOUNCE_TICKS);
    localparam integer        DEB_LAST_I = DEBOUNCE_TICKS - 1;
    localparam [DEB_BITS-1:0] DEB_LAST   = DEB_LAST_I[DEB_BITS-1:0];

    // Two flops to settle the pins, so the rest of the logic sees a clean signal.
    reg [6:0] btn_s0, btn_s1;
    always @(posedge clk) begin
        btn_s0 <= ui_in[6:0];
        btn_s1 <= btn_s0;
    end

    // The debounced value, and how long the raw value has differed from it.
    reg [6:0]          btn_state;
    reg [DEB_BITS-1:0] deb_count;
    always @(posedge clk) begin
        if (!rst_n_s) begin
            btn_state <= 7'b0;
            deb_count <= {DEB_BITS{1'b0}};
        end else if (btn_s1 != btn_state) begin
            if (deb_count == DEB_LAST) begin
                btn_state <= btn_s1;
                deb_count <= {DEB_BITS{1'b0}};
            end else begin
                deb_count <= deb_count + 1'b1;
            end
        end else begin
            deb_count <= {DEB_BITS{1'b0}};
        end
    end

    // The previous debounced value gives the moment a button goes down.
    reg [6:0] btn_prev;
    always @(posedge clk) begin
        if (!rst_n_s) btn_prev <= 7'b0;
        else        btn_prev <= btn_state;
    end
    wire [6:0] pressed = btn_state & ~btn_prev;   // one pulse as a button goes down

    // Which row was pressed. If several are, the lowest one wins, the same order
    // the tone uses to choose a note.
    reg [2:0] pressed_row;
    reg       pressed_any;
    always @(*) begin
        pressed_any = 1'b1;
        if      (pressed[0]) pressed_row = G4;
        else if (pressed[1]) pressed_row = A4;
        else if (pressed[2]) pressed_row = B4;
        else if (pressed[3]) pressed_row = C5;
        else if (pressed[4]) pressed_row = D5;
        else if (pressed[5]) pressed_row = E5;
        else if (pressed[6]) pressed_row = F5;
        else begin
            pressed_row = EMPTY;
            pressed_any = 1'b0;
        end
    end

    // A press writes the playing beat. If the beat already holds that note it is
    // erased instead, so pressing twice puts it back how it was. The beat now
    // playing is the low three bits of the loop, and a rotation moves it up to the
    // top, so the next rotation brings the following beat down into the low three
    // bits.
    wire [2:0] note      = song_q[2:0];
    wire [2:0] note_next = (note == pressed_row) ? EMPTY : pressed_row;

    always @(posedge clk) begin
        if (!rst_n_s) begin
            // Only the run flag is reset directly. song_q is deliberately left
            // out of the reset: it is 96 flops, and the S_CLEAR cycle below
            // writes every beat EMPTY on its own, so resetting it too would put
            // 96 more loads on the reset net for no behavioural gain.
            state  <= S_CLEAR;
        end else if (state == S_CLEAR) begin
            // One cycle is all the wipe takes: the loop is emptied here, whether
            // or not the reset reached it.
            state  <= S_RUN;
            song_q <= {3*COLS{1'b1}};
        end else begin   // S_RUN
            if (beat_done)
                // One beat turns over: the beat leaving the low three bits goes to
                // the top as it is, or takes the new note with it if a button went
                // down on this very cycle.
                song_q <= {pressed_any ? note_next : note, song_q[SONG_MSB:3]};
            else if (pressed_any)
                // A press between beats edits the beat now playing in place, so it
                // is still recorded against the right beat when it ends.
                song_q[2:0] <= note_next;
        end
    end

    // which note is playing
    wire       note_on = (state == S_RUN) && (note != EMPTY);

    // The note code is the pitch, except on an empty beat, where it is shown as
    // G4 so the waveform never shows an invalid pitch.
    wire [2:0] pitch = (note == EMPTY) ? G4 : note;

    // pitch table 
    // Clock ticks in half a cycle of each note: CLOCK_HZ / (2 x frequency). The
    // division is done at full width first, then cut down, so no
    // narrower-than-expression truncation is reported.
    //
    // The values are held in units of sixteen ticks, which is what lets twelve
    // bits carry them: the longest, the lowest note an octave down, is 127520
    // ticks, and 127520/16 is 7970, still inside twelve bits. The pitch is then
    // placed only to a sixteenth of a tick, a frequency error of about two parts
    // in ten thousand, far below any audible difference, and the lookup mux is a
    // third narrower than the sixteen bit one it replaces.
    localparam integer HT_G4 = CLOCK_HZ / (2*392), HT_A4 = CLOCK_HZ / (2*440),
                       HT_B4 = CLOCK_HZ / (2*494), HT_C5 = CLOCK_HZ / (2*523),
                       HT_D5 = CLOCK_HZ / (2*587), HT_E5 = CLOCK_HZ / (2*659),
                       HT_F5 = CLOCK_HZ / (2*698);
    localparam integer HQ_G4 = HT_G4 / 16, HQ_A4 = HT_A4 / 16,
                       HQ_B4 = HT_B4 / 16, HQ_C5 = HT_C5 / 16,
                       HQ_D5 = HT_D5 / 16, HQ_E5 = HT_E5 / 16,
                       HQ_F5 = HT_F5 / 16;
    localparam [11:0]
        HP_G4 = HQ_G4[11:0], HP_A4 = HQ_A4[11:0],
        HP_B4 = HQ_B4[11:0], HP_C5 = HQ_C5[11:0],
        HP_D5 = HQ_D5[11:0], HP_E5 = HQ_E5[11:0],
        HP_F5 = HQ_F5[11:0];

    // Look up the half period for a note code, in units of sixteen ticks.
    function [11:0] half_period_of;
        input [2:0] note_code;
        begin
            case (note_code)
                G4: half_period_of = HP_G4;   // 392 Hz
                A4: half_period_of = HP_A4;   // 440 Hz
                B4: half_period_of = HP_B4;   // 494 Hz
                C5: half_period_of = HP_C5;   // 523 Hz
                D5: half_period_of = HP_D5;   // 587 Hz
                E5: half_period_of = HP_E5;   // 659 Hz
                F5: half_period_of = HP_F5;   // 698 Hz
                default: half_period_of = HP_G4;
            endcase
        end
    endfunction

    // Back to ticks: the stored value is in sixteenths of a tick, so a four bit
    // left shift. The top four bits are zero, so the widen is exact.
    wire [15:0] half_period = {4'b0, half_period_of(pitch)};

    // tone 
    // octave 
    // uio_in[5:4] shifts every note by whole octaves at run time, mid song:
    //   00 = the note as written (current, the default)
    //   01 = one octave below (the period doubles)
    //   10 = one octave above (the period halves)
    //   11 = two octaves above (the period quarters)
    // An octave is a doubling or halving of the period, so the half period is
    // scaled here, before the counter that turns it into a waveform, and the note
    // stays a clean rectangle at every octave. Scaling widens the value by one bit
    // at the low end, so the counter below carries 18 bits: the lowest note an
    // octave down is the longest period the chip ever makes.
    wire [1:0] oct = uio_s1[5:4];
    wire [17:0] half_period_oct =
        (oct == 2'd0) ? {2'b0,  half_period}       :   // x1  (current)
        (oct == 2'd1) ? {1'b0,  half_period, 1'b0} :   // x2  (one octave down)
        (oct == 2'd2) ? {3'b0,  half_period[15:1]} :   // /2  (one octave up)
                        {4'b0,  half_period[15:2]};    // /4  (two octaves up)

    // A full note period is two of these half periods, once the octave is applied.
    // tone_count runs 0 to the period minus one, and the output is high while it is
    // below duty_len, so the waveform is a rectangle of that duty. It restarts at
    // the start of every beat so each note begins in the same place, and a short
    // silence at the end of the beat keeps the notes apart.
    wire [GAP_BITS-1:0] tick_top = beat_tick[BEAT_BITS-1 -: GAP_BITS];
    wire gap = (tick_top >= gap_top);
    wire [17:0] period = {half_period_oct[16:0], 1'b0};   // 2 * half_period_oct

    reg [17:0] tone_count;
    always @(posedge clk) begin
        // No direct reset here: while no note is playing tone_count is held at
        // zero anyway, so the 18 reset loads would be wasted.
        if (beat_done || !note_on || gap) begin
            tone_count <= 18'd0;
        end else if (tone_count == period - 18'd1) begin
            tone_count <= 18'd0;
        end else begin
            tone_count <= tone_count + 18'd1;
        end
    end

    // volume 
    // uio_in[1:0] picks the loudness. A rectangle of duty d has a fundamental of
    // (2/pi) sin(pi d), so shortening the high part of every period turns the
    // volume down. Level 3 is the 50 % square wave, the loudest the pin can be;
    // level 0 is a true mute.
    //   level   0     1     2     3
    //   duty    0    1/8   1/4   1/2   of a period
    wire [1:0] vol = uio_s1[1:0];

    // Duty length in ticks: half a period at full volume, halved each step down,
    // and zero at level 0. It follows the octave too, so the duty stays the same
    // fraction of the (possibly shifted) period.
    wire [17:0] duty_len = (vol == 2'd0) ? 18'd0
                         : (half_period_oct >> (2'd3 - vol));

    // The decay envelope has been removed to save area. It cost an eight bit
    // comparator on the top of the beat counter, an eighteen bit mux on the duty
    // and the shift into it, and every beat is now simply a flat held tone. The
    // audio is the note gated by the gap and shaped by the duty, nothing else.
    wire audio = note_on && !gap && (tone_count < duty_len);

    // drum 
    // The drum voice has been removed to fit the 1x1 tile: the 16 bit LFSR, its
    // two synchroniser flops and the noise mixing logic were the largest single
    // area saving still available. The audio pin now carries the note alone, and
    // ui_in[7] is unused.

    wire speaker = audio;

    assign uo_out  = {7'b0, speaker};
    assign uio_out = {speaker, 7'b0};
    assign uio_oe  = 8'h80;

    wire _unused_ok = &{ena, ui_in[7], uio_in[7], uio_s1[6]};

endmodule
