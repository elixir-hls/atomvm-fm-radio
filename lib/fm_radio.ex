defmodule FMRadio do
  @moduledoc """
  A stereo FM radio described in Elixir. The RTL-SDR's IQ goes from the USB host through the
  demodulator to the I2S amplifiers inside the FPGA; Elixir sets the RTL-SDR up, starts /
  stops the instance `radio` and controls it while it runs (tuning, volume, level).
  """
  # the USB host, the amplifiers' and the display's pins: the board's (config/tang25k_riscv.exs, config/kr260.exs)
  use EHLS, blocks: :config, peripherals: [:lcd]
  import EHLS.Stream

  # Saturation, to 16 bits and to the 8 bits of offset binary
  @spec sat16(s32) :: s16
  def sat16(v) do
    if v > 32767, do: 32767, else: if(v < -32768, do: -32768, else: v)
  end

  @spec offset8(s32) :: u8
  def offset8(v) do
    if v > 127, do: 255, else: if(v < -128, do: 0, else: v + 128)
  end

  # The volume, gain / 256 on both channels (32 = -18 dB, at most 256): in the radio the
  # level gain_hw gives, set while playing with gain_hw(g)
  @spec volume(u32, u9) :: u32
  def volume(frame, gain) do
    g = if gain > 256, do: 256, else: gain
    l = signed(frame &&& 0xFFFF, 16) * g >>> 8
    r = signed(frame >>> 16, 16) * g >>> 8
    (l &&& 0xFFFF) ||| (r &&& 0xFFFF) <<< 16
  end

  # The peak level of the audio (decaying by 2^-12 per sample, ~85 ms), after each frame:
  # radio(:value, :level) reads the last while playing
  @spec level(u32, u16) :: {[u16], u16}
  def level(frame, peak) do
    v = signed(frame &&& 0xFFFF, 16)
    a = if v < 0, do: -v, else: v
    decayed = peak - (peak >>> 12)
    peak2 = if a > decayed, do: a, else: decayed
    {[peak2], peak2}
  end

  # IQ bytes (I, Q, I, Q, ...; offset binary) -> one {I[15:8], Q[7:0]} word per sample, the
  # bytes as signed values (so that a zero-filled history means silence): every other byte
  # produces nothing (an empty list)
  @spec iq_pair(u8, {u8, u8}) :: {[u16], {u8, u8}}
  def iq_pair(b, st) do
    {have_i, i} = st
    if have_i == 1, do: {[(i <<< 8 ||| b) ^^^ 0x8080], {0, 0}}, else: {[], {1, b}}
  end

  # The channel filter (31 taps, 120 kHz low-pass, symmetric) on I and Q: signed {I, Q} in,
  # offset binary out (rounded, saturated to 8 bits). One symmetric pair per loop iteration;
  # tap k on the k-th newest of the chunk. Bit-exact with chan_fir.v (test/ref/chan.sh).
  @chan FMCoeffs.chan()

  @spec chan_tap(tuple(u16, 31)) :: u16
  def chan_tap(w) do
    {ai, aq} =
      for k <- 0..15, reduce: {0, 0} do
        {ai, aq} ->
          a = elem(w, 30 - k)
          b = elem(w, k)
          c = Enum.at(@chan, k)
          # pairs (k, 30 - k); the centre tap (15) once
          {bi, bq} = if k == 15, do: {0, 0}, else: {signed(b >>> 8, 8), signed(b &&& 0xFF, 8)}
          {signed(ai + (signed(a >>> 8, 8) + bi) * c, 32), signed(aq + (signed(a &&& 0xFF, 8) + bq) * c, 32)}
      end

    yi = (ai + 32768) >>> 16
    yq = (aq + 32768) >>> 16
    (offset8(yi) <<< 8) ||| offset8(yq)
  end

  # The FM discriminator: the phase of each IQ sample by CORDIC (vectoring mode, 15
  # micro-rotations, 2^16 units per turn), then the difference to the previous phase (the
  # instantaneous frequency, 75 kHz = 5120 at 960 kS/s). Bit-exact with fm_disc.v
  # (test/ref/disc.sh).
  @atan [8192, 4836, 2555, 1297, 651, 326, 163, 81, 41, 20, 10, 5, 3, 1, 1, 0]

  @spec phase(u16) :: u16
  def phase(iq) do
    i = (iq >>> 8 &&& 0xFF) - 128
    q = (iq &&& 0xFF) - 128
    # into the right half plane (x >= 0)
    {x0, y0, z0} = if i < 0, do: {-(i <<< 9), -(q <<< 9), 0x8000}, else: {i <<< 9, q <<< 9, 0}

    # 16 loop iterations of one micro-rotation each (a `for` loop: the kernel keeps it a loop); the 16th rotates
    # by atan 0, so z stays as after 15
    {_x, _y, z} =
      for k <- 0..15, reduce: {x0, y0, z0} do
        {x, y, z} ->
          if y >= 0 do
            {signed(x + (y >>> k), 21), signed(y - (x >>> k), 21), unsigned(z + Enum.at(@atan, k), 16)}
          else
            {signed(x - (y >>> k), 21), signed(y + (x >>> k), 21), unsigned(z - Enum.at(@atan, k), 16)}
          end
      end

    z
  end

  @spec phase_step(u16, u16) :: {[s16], u16}
  def phase_step(ph, prev) do
    {[signed(ph - prev, 16)], ph}
  end

  @fir1 FMCoeffs.fir1()
  @fir2 FMCoeffs.fir2()

  # The FIRs as pure functions of a chunk of the stream (elem(w, i), 0 the oldest; tap k on
  # the k-th newest); chunk_every(n, k, :discard) |> map(&f/1) places each one as a
  # time-multiplexed kernel (a ring buffer in a memory, the taps in a loop). Bit-exact with
  # fir_dec.v (test/ref/fir.sh).

  # d (s16, 960 kS/s) -> MPX x (s18): 32 taps, saturated (every 4th: 240 kS/s)
  @spec mpx_tap(tuple(s16, 32)) :: s18
  def mpx_tap(w) do
    v = Enum.sum(for k <- 0..31, do: elem(w, 31 - k) * Enum.at(@fir1, k)) >>> 15
    if v > 131_071, do: 131_071, else: if(v < -131_072, do: -131_072, else: v)
  end

  # Stereo. The pilot PLL locks to the 19 kHz pilot and mixes the L-R channel down from 38
  # kHz: each MPX sample x becomes {x, m} (a tuple: one element, both in one clock). It also
  # measures the pilot: over each window of 2^14 samples (68 ms) the sums of its low-passed
  # in-phase and quadrature parts, at the window's end their means (saturated to 16 bits) in
  # `pilot` {Q[31:16], I[15:0]} and the window count in `win` (bits 21:14; bits 13:0 count
  # the samples). The last window goes out beside {x, m}, for FMStereo (pilot/0). Bit-exact
  # with stereo_pll.v (test/ref/stereo.sh) but for its integrator, held within +-2^20 here (the
  # reference test never reaches it). The sums fit 32 bits: |i_lp|, |q_lp| < 2^17.
  @sin FMCoeffs.sin()

  @spec pilot_pll(s18, {u32, s32, s24, s24, u32, s32, s32, u32}) ::
          {[{{s18, s20}, {u8, s16, s16}}], {u32, s32, s24, s24, u32, s32, s32, u32}}
  def pilot_pll(x, st) do
    {theta, integ, i_lp, q_lp, win, si, sq, pilot} = st
    a = theta >>> 22
    s1 = Enum.at(@sin, a)
    c1 = Enum.at(@sin, a + 256 &&& 0x3FF)
    s2 = Enum.at(@sin, theta >>> 21 &&& 0x3FF)
    # phase detector, L-R (the subcarrier sin(2 theta)), the pilot's I / Q (low-passed)
    pd = x * c1
    m = (x * s2) >>> 14
    i2 = signed(i_lp + (((x * s1) >>> 15) - i_lp + 128 >>> 8), 24)
    q2 = signed(q_lp + ((pd >>> 15) - q_lp + 128 >>> 8), 24)
    # the integrator held within +-2^20 (+-58 Hz; locked it stays within +-2^15): through the
    # noise between stations it wound up to the PLL's whole frequency, and never locked again
    integ1 = integ + (pd >>> 16)
    integ2 = if integ1 > 1_048_576, do: 1_048_576, else: if(integ1 < -1_048_576, do: -1_048_576, else: integ1)
    theta2 = unsigned(theta + 0x14444444 + (pd >>> 6) + integ2, 32)
    # the window: the sums, at its last sample the means and the next window count
    si2 = signed(si + i2, 32)
    sq2 = signed(sq + q2, 32)
    win2 = unsigned(win + 1, 22)

    {si3, sq3, pilot2} =
      if (win &&& 0x3FFF) == 0x3FFF do
        mi = si2 >>> 14
        mq = sq2 >>> 14
        pi = sat16(mi)
        pq = sat16(mq)
        {0, 0, (pi &&& 0xFFFF) ||| (pq &&& 0xFFFF) <<< 16}
      else
        {si2, sq2, pilot}
      end

    window = {win2 >>> 14, signed(pilot2 &&& 0xFFFF, 16), signed(pilot2 >>> 16, 16)}
    {[{{x, m}, window}], {theta2, integ2, i2, q2, win2, si3, sq3, pilot2}}
  end

  # the two parts of what the PLL gives: the channels, the pilot's last window
  @spec channels({{s18, s20}, {u8, s16, s16}}) :: {s18, s20}
  def channels({xm, _window}), do: xm
  @spec window({{s18, s20}, {u8, s16, s16}}) :: {u8, s16, s16}
  def window({_xm, window}), do: window

  # {x, m} (240 kS/s) -> {L+R, L-R} (s22 each, 48 kHz): FIR2 (224 taps, every 5th) on both, in
  # one loop (two buffer reads and one coefficient per tap). A chunk of 225, its oldest without a
  # tap: the outputs fall on the 5th sample of each 5, as in fir_dec.v (PHASE 4)
  @spec stereo_tap(tuple({s18, s20}, 225)) :: {s22, s22}
  def stereo_tap(w) do
    {s, d} =
      for k <- 0..223, reduce: {0, 0} do
        {s, d} ->
          {x, m} = elem(w, 224 - k)
          c = Enum.at(@fir2, k)
          {signed(s + x * c, 44), signed(d + m * c, 46)}
      end

    {s >>> 17, d >>> 17}
  end

  # {L+R, L-R} -> a frame {R, L} (16 bits each): DC block (rounded, 2^-10), blend (0 = mono
  # .. 256 = full stereo, a level after the state), matrix, 50 us de-emphasis per channel,
  # saturation. Bit-exact with stereo_out.v.
  @spec stereo_out({s22, s22}, {s22, s32, s32}, u9) :: {[u32], {s22, s32, s32}}
  def stereo_out(sd, st, blend) do
    {s, d} = sd
    {dc, yl, yr} = st
    dc2 = signed(dc + ((s - dc + 512) >>> 10), 22)
    sp = signed(s - dc2, 22)
    dg = (d * blend) >>> 8
    l = signed(sp + dg, 24)
    r = signed(sp - dg, 24)
    yl2 = yl + (((l <<< 8) - yl) * 87 >>> 8)
    yr2 = yr + (((r <<< 8) - yr) * 87 >>> 8)
    vl = yl2 >>> 8
    vr = yr2 >>> 8
    ol = sat16(vl)
    orr = sat16(vr)
    {[(ol &&& 0xFFFF) ||| (orr &&& 0xFFFF) <<< 16], {dc2, yl2, yr2}}
  end

  # The demodulator in stream functions, each one compared with the reference Verilog
  # (test/ref/*.sh): on the CPU they take a list and give a stream, from the initial states.

  # signed {I, Q} words -> the channel filter's output (offset binary)
  @spec channel(stream(u16)) :: stream(u16)
  def channel(iq) do
    iq |> chunk_every(31, 1, :discard) |> map(&chan_tap/1)
  end

  # {I, Q} (offset binary) -> the instantaneous frequency d (960 kS/s)
  @spec discriminator(stream(u16)) :: stream(s16)
  def discriminator(iq) do
    iq |> map(&phase/1) |> transform(0, &phase_step/2)
  end

  # d -> MPX x (FIR /4: 240 kS/s)
  @spec mpx(stream(s16)) :: stream(s18)
  def mpx(d) do
    d |> chunk_every(32, 4, :discard) |> map(&mpx_tap/1)
  end

  # MPX x -> {{x, m}, the pilot's last window}: the pilot PLL
  @spec locked(stream(s18)) :: stream({{s18, s20}, {u8, s16, s16}})
  def locked(x) do
    x |> transform({0, 0, 0, 0, 0, 0, 0, 0}, &pilot_pll/2)
  end

  # {x, m} -> {R, L} frames at 48 kHz: FIR /5 on {L+R, L-R}, blend (0 = mono .. 256 = full
  # stereo), matrix, de-emphasis
  @spec stereo(stream({s18, s20}), u9) :: stream(u32)
  def stereo(xm, blend) do
    xm
    |> chunk_every(225, 5, :discard) |> map(&stereo_tap/1)
    |> transform({0, 0, 0}, &stereo_out(&1, &2, blend))
  end

  # what the CPU changes while the radio plays: the volume and the stereo blend, levels the
  # radio's functions read at each sample
  @spec gain_hw(u9) :: u9
  definstance gain_hw(g), initial: 6 do
    g
  end

  @spec blend_hw(u9) :: u9
  definstance blend_hw(b), initial: 256 do
    b
  end

  definstance radio do
    locked = usb_bulk_in() |> transform({0, 0}, &iq_pair/2) |> channel() |> discriminator() |> mpx() |> locked()
    locked |> map(&window/1) |> hold(:pilot)

    frames = locked |> map(&channels/1) |> stereo(blend_hw(:value))
    frames |> transform(0, &level/2) |> hold(:level)
    frames |> map(&volume(&1, gain_hw(:value))) |> i2s_out()
  end

  # the station the radio starts on (82.5 MHz: NHK-FM in the Kanto region)
  @freq 82_500_000

  @doc """
  The radio with its touch screen panel (FMPanel): plays the station it starts on (`@freq`),
  tuning and volume from the panel; the stereo blend from the pilot (FMStereo). Runs until
  the board is reset.
  """
  def start do
    play_at(@freq)
    FMPanel.run(@freq)
  end

  defp play_at(freq) do
    IO.puts("fm: open RTL-SDR at #{mhz(freq)} MHz: #{inspect(open(freq, 3))}")
    # (one that failed: the panel's watchdog opens it again)
    IO.puts("fm: IQ into the FPGA: #{inspect(RTLSDR.start())}")
  end

  @doc """
  Plays the station it starts on (`@freq`) in stereo and works the controls while the
  radio runs: the level and the pilot every second, mono and back to stereo, a station
  1 MHz up and back (FMDemo, 32 s).
  """
  def demo do
    play_at(@freq)
    other = @freq + 1_000_000

    steps = [
      {0, "#{mhz(@freq)} MHz, stereo", fn -> :ok end},
      {8, "mono (blend 0)", fn -> blend_hw(0) end},
      {14, "stereo (blend 256)", fn -> blend_hw(256) end},
      {20, "tune #{mhz(other)} MHz", fn -> RTLSDR.tune(other) end},
      {26, "tune #{mhz(@freq)} MHz", fn -> RTLSDR.tune(@freq) end}
    ]

    play(0, 32, steps)
    %{transfers: n, errors: errs} = RTLSDR.stats()
    IO.puts("fm: USB transfers #{n}, errors #{errs}")
    RTLSDR.stop()
    radio(:stop)
    :ok
  end

  @doc """
  The pilot PLL's last window (2^14 MPX samples, 68 ms): {window count (8 bits), the pilot's
  in-phase level, its quadrature} (signed 16 bit each).
  """
  def pilot, do: radio(:value, :pilot)

  # Hz -> "82.5"
  defp mhz(f) do
    d = div(f + 50_000, 100_000)
    "#{div(d, 10)}.#{rem(d, 10)}"
  end

  # a control transfer of the tuner's init fails now and then ({:error, {:init, n}}): again
  def open(freq, tries) do
    case RTLSDR.open(freq, 0) do
      {:error, _} = e when tries > 1 ->
        IO.puts("fm: open: #{inspect(e)}, again")
        open(freq, tries - 1)

      r ->
        r
    end
  end

  defp play(t, stop, _steps) when t >= stop, do: :ok

  defp play(t, stop, steps) do
    steps =
      case steps do
        [{^t, what, f} | rest] ->
          IO.puts("fm: #{t} s: #{what} -> #{inspect(f.())}")
          rest

        _ ->
          steps
      end

    :timer.sleep(1000)
    {seq, pilot_i, pilot_q} = pilot()
    IO.puts("fm: #{t + 1} s: level #{radio(:value, :level)}, pilot window #{seq}: #{pilot_i} / #{pilot_q}")
    play(t + 1, stop, steps)
  end
end
