/*
 * Music looper chip: records notes from seven buttons and plays them back as a
 * loop, one note per beat, as a square wave on one pin.
 *
 *   ui_in[6:0]  seven note buttons, one per pitch (row 0 = lowest)
 *   ui_in[7]    unused; tie it low. The drum voice has been removed to save area
 *   uio_in[1:0] volume: 00 = 0 %, 01 = 25 %, 10 = 50 %, 11 = 100 %
 *   uio_in[3:2] tempo: 00 = BPM (the parameter, 240 by default), 01 = 2x BPM,
 *               10 = BPM/2, 11 = BPM/4; selected at run time, no rebuild needed
 *   uio_in[5:4] octave: 00 = as written, 01 = one octave down, 10 = one octave
 *               up, 11 = two octaves up; selected at run time, mid song
 *   uio_in[6]   decay: 0 = a flat held tone every beat, 1 = each note starts
 *               loud and fades away, so the loop sounds plucked rather than held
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
    // are below. Every tempo, octave, volume and decay path then begins at a flop
    // rather than at an input pin, which keeps the pin's own delay out of the
    // comparisons the tempo and tone logic make.
    reg [6:0] uio_s0, uio_s1;
    always @(posedge clk) begin
        uio_s0 <= uio_in[6:0];
        uio_s1 <= uio_s0;
    end

    // timing 
    // One beat lasts 60/BPM seconds, which is this many clock ticks. Divide
    // before multiplying: CLOCK_HZ * 60 is 3,000,000,000 at 50 MHz, which
    // overflows a 32 bit integer, so the value would go negative and freeze the
    // beat counter for good. Dividing first keeps every value in range.
    //
    // uio_in[3:2] selects the tempo at run time, as a multiple of BPM:
    //   00 = x1 (BPM, the default)   01 = x2
    //   10 = x1/2                    11 = x1/4 (slowest)
    // The slowest tempo makes the longest beat, and that sets the counter width.
    localparam integer BEAT_TICKS = 60 * (CLOCK_HZ / BPM);   // one beat at BPM
    localparam integer BEAT_FAST2 = BEAT_TICKS / 2;          // double tempo
    localparam integer BEAT_SLOW2 = BEAT_TICKS * 2;          // half tempo
    localparam integer BEAT_SLOW4 = BEAT_TICKS * 4;          // quarter tempo
    localparam integer BEAT_MAX   = BEAT_SLOW4;              // the longest beat
    localparam integer BEAT_BITS  = $clog2(BEAT_MAX);
    // Beat length in clock ticks for the selected tempo, cut to the counter's
    // width so every comparison below has like widths on both sides.
    wire [1:0] tempo = uio_s1[3:2];
    wire [BEAT_BITS-1:0] beat_ticks =
        (tempo == 2'd0) ? BEAT_TICKS[BEAT_BITS-1:0] :
        (tempo == 2'd1) ? BEAT_FAST2[BEAT_BITS-1:0] :
        (tempo == 2'd2) ? BEAT_SLOW2[BEAT_BITS-1:0] :
                          BEAT_SLOW4[BEAT_BITS-1:0];
    // One less than a full beat, and the gap threshold, both at the counter's
    // width so the end-of-beat and gap tests compare like widths.
    wire [BEAT_BITS-1:0] beat_last  = beat_ticks - 1'b1;
    // The gap is the last eighth of the beat: where the beat counter passes
    // beat_ticks - beat_ticks/8. That threshold is kept in the top bits only, and
    // compared on the top bits only, exactly as the decay step further down is.
    // The low bits could move the step by at most one part in 256 of a beat, far
    // below what can be heard, and it saves a full width subtractor and a full
    // width comparator on the path that gates the audio.
    localparam integer GAP_BITS = 8;
    wire [GAP_BITS-1:0] beat_top = beat_ticks[BEAT_BITS-1 -: GAP_BITS];
    wire [GAP_BITS-1:0] gap_top  = beat_top - (beat_top >> 3);

    // song
    // 32 columns, one per beat, each holding one note code. EMPTY means nothing
    // plays on that beat. One code per beat, rather than a bit per row, is what
    // keeps the memory small enough to fit a 1x1 tile.
    reg [2:0] song [0:COLS-1];

    // On reset the memory is wiped, one column a clock, before the loop begins.
    localparam S_CLEAR = 1'b0, S_RUN = 1'b1;
    reg       state;
    reg [4:0] clear_col;

    // tempo 
    // beat_tick counts clock ticks up to one beat, whose length beat_ticks above
    // sets from uio_in[3:2]. column is the beat now playing.
    reg [BEAT_BITS-1:0] beat_tick;
    reg [4:0]           column;
    wire beat_done = (beat_tick == beat_last);

    always @(posedge clk) begin
        if (!rst_n) begin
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
        if (!rst_n) begin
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
        if (!rst_n) btn_prev <= 7'b0;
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
    // erased instead, so pressing twice puts it back how it was.
    always @(posedge clk) begin
        if (!rst_n) begin
            state     <= S_CLEAR;
            clear_col <= 5'd0;
        end else case (state)
            S_CLEAR: begin
                song[clear_col] <= EMPTY;
                if (clear_col == LAST_COL)
                    state <= S_RUN;
                else
                    clear_col <= clear_col + 5'd1;
            end
            default: begin   // S_RUN
                if (pressed_any)
                    song[column] <= (song[column] == pressed_row) ? EMPTY : pressed_row;
            end
        endcase
    end

    // which note is playing
    wire [2:0] note = song[column];
    wire       note_on = (state == S_RUN) && (note != EMPTY);

    // The note code is the pitch, except on an empty beat, where it is shown as
    // G4 so the waveform never shows an invalid pitch.
    wire [2:0] pitch = (note == EMPTY) ? G4 : note;

    // pitch table 
    // Clock ticks in half a cycle of each note: CLOCK_HZ / (2 x frequency).
    // The division is done at full width first, then cut to 16 bits, so no
    // narrower-than-expression truncation is reported.
    localparam integer HT_G4 = CLOCK_HZ / (2*392), HT_A4 = CLOCK_HZ / (2*440),
                       HT_B4 = CLOCK_HZ / (2*494), HT_C5 = CLOCK_HZ / (2*523),
                       HT_D5 = CLOCK_HZ / (2*587), HT_E5 = CLOCK_HZ / (2*659),
                       HT_F5 = CLOCK_HZ / (2*698);
    localparam [15:0]
        HP_G4 = HT_G4[15:0], HP_A4 = HT_A4[15:0],
        HP_B4 = HT_B4[15:0], HP_C5 = HT_C5[15:0],
        HP_D5 = HT_D5[15:0], HP_E5 = HT_E5[15:0],
        HP_F5 = HT_F5[15:0];

    // Look up the half period for a note code.
    function [15:0] half_period_of;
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

    wire [15:0] half_period = half_period_of(pitch);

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
        if (!rst_n || beat_done || !note_on || gap) begin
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

    // decay 
    // uio_in[6] switches the envelope on and off. Off, every beat holds a flat,
    // organ like tone. On, the duty is shortened over the second half of the
    // beat, so each note starts loud and fades to a quarter and the loop sounds
    // plucked rather than held. Because it is the duty that shrinks, and so the
    // volume, this needs a mux on the duty, not a multiplier.
    //
    // This is the smallest form of the feature: one narrow comparator, rather
    // than three full width ones and a subtractor. Only the top DECAY_BITS of the
    // beat counter and of half a beat are compared, which is plenty to place the
    // step and keeps the comparison a fraction of the beat, so it sounds the same
    // at every tempo. Raising DECAY_BITS places the step more precisely, at the
    // cost of a wider comparator.
    localparam integer DECAY_BITS = 8;
    wire        decay_on = uio_s1[6];
    // Top bits of the beat counter, and of half a beat. A right shift's vacated
    // top bit is zero, so half_hi is just bit selection: no subtractor, no shift.
    wire [DECAY_BITS-1:0] tick_hi = beat_tick[BEAT_BITS-1 -: DECAY_BITS];
    wire [DECAY_BITS-1:0] half_hi = {1'b0, beat_ticks[BEAT_BITS-1 -: DECAY_BITS-1]};
    wire        decay_late = (tick_hi >= half_hi);

    // Full duty for the first half of the beat, a quarter for the second. Off,
    // the plain duty is used and the sound is exactly as before.
    wire [17:0] duty_env = (decay_on && decay_late) ? (duty_len >> 2) : duty_len;

    wire audio = note_on && !gap && (tone_count < duty_env);

    // drum 
    // The drum voice has been removed to fit the 1x1 tile: the 16 bit LFSR, its
    // two synchroniser flops and the noise mixing logic were the largest single
    // area saving still available. The audio pin now carries the note alone, and
    // ui_in[7] is unused.

    wire speaker = audio;

    assign uo_out  = {7'b0, speaker};
    assign uio_out = {speaker, 7'b0};
    assign uio_oe  = 8'h80;

    wire _unused_ok = &{ena, ui_in[7], uio_in[7]};

endmodule
