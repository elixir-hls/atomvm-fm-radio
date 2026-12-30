defmodule FMMono do
  @moduledoc """
  The mono end of the FM radio before stereo (P3): L+R only, for the reference tests
  (test/ref/fir.sh, mono_out.sh): stream functions, run on the CPU. Not built into the SoC.
  """
  use EHLS
  import EHLS.Stream

  @fir2 FMCoeffs.fir2()

  # MPX x (s18, 240 kS/s) -> L+R (s22): 224 taps (every 5th: 48 kHz)
  @spec audio_tap(tuple(s18, 225)) :: s22
  def audio_tap(w) do
    Enum.sum(for k <- 0..223, do: elem(w, 224 - k) * Enum.at(@fir2, k)) >>> 17
  end

  # L+R at 48 kHz (s22 in a word) -> a mono frame: DC block (rounded, 2^-10), 50 us
  # de-emphasis (y += ((v << 8) - y) * 87 >> 8), saturation to 16 bits. Bit-exact with
  # stereo_out.v at blend 0 (test/ref/mono_out.sh).
  @spec deemphasis(s32, {s32, s32}) :: {[u32], {s32, s32}}
  def deemphasis(s, st) do
    {dc, y} = st
    dc2 = dc + ((s - dc + 512) >>> 10)
    sp = s - dc2
    y2 = y + (((sp <<< 8) - y) * 87 >>> 8)
    v = y2 >>> 8
    o = if v > 32767, do: 32767, else: if(v < -32768, do: -32768, else: v)
    {[(o &&& 0xFFFF) ||| (o &&& 0xFFFF) <<< 16], {signed(dc2, 32), signed(y2, 32)}}
  end

  # MPX x -> L+R at 48 kHz (FIR /5)
  @spec audio(stream(s18)) :: stream(s22)
  def audio(x) do
    x |> chunk_every(225, 5, :discard) |> map(&audio_tap/1)
  end

  @spec mono(stream(s18)) :: stream(u32)
  def mono(x) do
    x |> audio() |> transform({0, 0}, &deemphasis/2)
  end
end
