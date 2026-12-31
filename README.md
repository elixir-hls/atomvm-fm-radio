# elixir-hls-fm-radio

English | [日本語](README.ja.md)

A stereo FM radio written in Elixir, from the demodulator in the FPGA to the touch panel on the CPU.
**The same Elixir code runs on two boards whose CPUs and FPGA makers are different.**

<table>
<tr>
<td width="41%"><img src="docs/images/fm_radio.jpg" alt="The radio on the Tang Primer 25K: RTL-SDR, USB hub, Dock, USB3300 ULPI board, two I2S amplifiers and the 3.5inch display"></td>
<td width="59%"><img src="docs/images/fm_radio_kr260.jpg" alt="The radio on the KR260: RTL-SDR in a USB port, two I2S amplifiers on PMOD1 and the 3.5inch display on the Raspberry Pi header"></td>
</tr>
<tr>
<td align="center"><b>Sipeed Tang Primer 25K</b><br>Gowin FPGA, RISC-V, AtomVM</td>
<td align="center"><b>AMD KR260</b><br>AMD FPGA, Arm, Nerves</td>
</tr>
</table>

The demodulator, the stereo blend and the panel are the files in [lib/](lib), used as they are for both boards.
`MIX_TARGET` chooses the board when the radio is built:

```sh
MIX_TARGET=tang25k_riscv mix ehls.build    # the default
MIX_TARGET=kr260 mix ehls.build
```

| | Tang Primer 25K | KR260 |
|---|---|---|
| FPGA | Gowin GW5A-25 | AMD Zynq UltraScale+ (Kria K26) |
| CPU | RISC-V (VexRiscv), a circuit in the FPGA | Arm Cortex-A53, four cores beside the FPGA |
| Elixir runs on | AtomVM (Zephyr) | the Erlang VM (Nerves, Linux) |
| The RTL-SDR's USB | a USB host in the FPGA | the board's USB port, its data straight into the FPGA |
| FPGA logic used | 65% (with the [soft USB PHY](#on-the-soft-usb-phy-no-usb3300)) | 5% |
| FPGA tool | Gowin IDE | Vivado |
| Parts and pins | [config/tang25k_riscv.exs](config/tang25k_riscv.exs) | [config/kr260.exs](config/kr260.exs) |

What differs is outside lib/: the config of each board, its packages in [mix.exs](mix.exs), and for the
KR260 the files Nerves starts from ([nerves/](nerves), rel/, rootfs_overlay/). The packages hide the rest, such as whose USB
host it is.

On both, the RTL-SDR's IQ goes through the demodulator to the I2S amplifiers without passing through
the CPU, while Elixir on the CPU runs the touch screen panel.

The radio is built with [elixir-hls](https://github.com/elixir-hls/elixir-hls) (EHLS), a development environment for
writing the whole of a system with an FPGA in Elixir, and its packages:
[ehls_tang25k_riscv](https://github.com/elixir-hls/ehls_tang25k_riscv) (the Tang),
[ehls_usb_host](https://github.com/elixir-hls/ehls_usb_host) (the Tang's USB host),
[ehls_rtlsdr](https://github.com/elixir-hls/ehls_rtlsdr),
and [ehls_blocks](https://github.com/elixir-hls/ehls_blocks) (I2S and ILI9486). The KR260 build also uses
[ehls_kr260](https://github.com/elixir-hls/ehls_kr260) and [ehls_nerves](https://github.com/elixir-hls/ehls_nerves).

## The code

```elixir
use EHLS,
  blocks: :config,   # the board's: config/tang25k_riscv.exs, config/kr260.exs
  peripherals: [:lcd]
import EHLS.Stream

# the demodulator in four stream functions (lib/fm_radio.ex), joined with |>
@spec channel(stream(u16)) :: stream(u16)                             # channel filter
def channel(iq) do
  iq |> chunk_every(31, 1, :discard) |> map(&chan_tap/1)
end

@spec discriminator(stream(u16)) :: stream(s16)                       # CORDIC phase, its difference: FM
def discriminator(iq) do
  iq |> map(&phase/1) |> transform(0, &phase_step/2)
end

@spec mpx(stream(s16)) :: stream(s18)                                 # FIR /4: MPX at 240 kS/s
def mpx(d) do
  d |> chunk_every(32, 4, :discard) |> map(&mpx_tap/1)
end

@spec locked(stream(s18)) :: stream({{s18, s20}, {u8, s16, s16}})
def locked(x) do
  x |> transform({0, 0, 0, 0, 0, 0, 0, 0}, &pilot_pll/2)              # 19 kHz pilot PLL: {MPX, L-R mixed down}, the pilot's last window
end

@spec stereo(stream({s18, s20}), u9) :: stream(u32)                   # blend: 0 mono .. 256 stereo
def stereo(xm, blend) do
  xm
  |> chunk_every(225, 5, :discard) |> map(&stereo_tap/1)              # FIR /5: {L+R, L-R} at 48 kHz
  |> transform({0, 0, 0}, &stereo_out(&1, &2, blend))                # blend, matrix, de-emphasis -> {R, L}
end

@spec gain_hw(u9) :: u9
definstance gain_hw(g), initial: 6 do                          # what the CPU changes while it plays:
  g                                                                   # levels the radio's functions read
end

@spec blend_hw(u9) :: u9
definstance blend_hw(b), initial: 256 do
  b
end

definstance radio do
  locked = usb_bulk_in() |> transform({0, 0}, &iq_pair/2) |> channel() |> discriminator() |> mpx() |> locked()   # IQ bytes -> frequency -> MPX -> pilot PLL
  locked |> map(&window/1) |> hold(:pilot)                            # read by FMRadio.pilot()

  frames = locked |> map(&channels/1) |> stereo(blend_hw(:value))
  frames |> transform(0, &level/2) |> hold(:level)                    # peak level, radio(:value, :level)
  frames |> map(&volume(&1, gain_hw(:value))) |> i2s_out()            # gain
end
```

`FMRadio.start` plays the station it starts on (`@freq` in lib/fm_radio.ex: 82.5 MHz, NHK-FM
in the Kanto region) with the panel (lib/fm_panel.ex, one process) on the 3.5inch
RPi Display:

```
  82.5 MHz                     STEREO
                               NHK-FM        station name (Kanto list)
  VOL 4   LVL -18dB  SN 52dB                 volume 0..15 (3 dB steps; 4 at start), peak level, pilot / noise
 [ -1.0 ] [ -0.1 ] [ +0.1 ] [ +1.0 ]         tuning, MHz (76.0 .. 95.0, wraps around)
 [ VOL- ] [ VOL+ ] [ <ST  ] [  ST> ]         volume, previous / next station of the list
```

Tuning and volume repeat while held. The stereo blend follows the pilot as in
usb-rtl-sdr-tang25k (FMStereo): the pilot PLL measures the pilot over windows of 68 ms, and
its level against its quadrature's spread over the last 32 windows (pilot / noise, SN) sets
the L-R weight: mono at 36 dB or less, full stereo from 44 dB, linear in between, rising
quickly and falling slowly; STEREO while the weight is at least half.
Touching STEREO / MONO forces mono (`[MONO]`) and touching it again goes back to the pilot's
weight, to hear the two one after the other.
The screen redraws only what changed, the status line at most once a second. When the IQ
stops for a second the panel opens the RTL-SDR again. `FMDemo` is a scripted run instead
(mono / stereo, two stations, 32 s).

The radio from the console:

```elixir
FMRadio.gain_hw(16)                 # volume
FMRadio.blend_hw(0)                 # mono (256: stereo)
FMRadio.radio(:value, :level)       # peak level
FMRadio.pilot()                     # the last pilot window: {count, pilot I, pilot Q}
RTLSDR.tune(80_000_000)             # another station
```

## Build and run

This section is about the Tang; for the KR260 see [On the KR260](#on-the-kr260).

What has to be installed first (the README of atomvm-tang25k and of elixir-hls tell more):

- Sipeed Tang Primer 25K + Dock with the SDRAM module, the parts of [Hardware](#hardware)
- Elixir 1.18 or later, Erlang/OTP (tested 28.3), rebar3, gperf, cmake, ninja, python3
- Icarus Verilog (iverilog, tested 12.0; every kernel is simulated in the build):
  `sudo apt install iverilog` on Ubuntu / Debian, `brew install icarus-verilog` on macOS
- The Gowin IDE (developed with V1.9.11.03 Education), its directory in `GOWIN_HOME`
- The CIRCT 1.160.0 release binaries, their directory in `CIRCT_BIN`
- A Zephyr v4.4.2 workspace (`ZEPHYR_WORKSPACE`, default `~/zephyrproject`) and Zephyr SDK 1.0.1
- openFPGALoader 1.1.1 or later, and `ftdi_sio` for the board's UART

Everything else comes with Mix: `mix deps.get` puts the target (ehls_tang25k_riscv), elixir-hls,
atomvm-tang25k and the four block packages into deps/ from Hex, at the versions of mix.lock.

```sh
git clone https://github.com/elixir-hls/elixir-hls-fm-radio.git && cd elixir-hls-fm-radio
mix deps.get
mix ehls.setup                                        # once for the machine: the base's LiteX, AtomVM and
                                                      # host tools (in ~/.cache/ehls, some tens of minutes)

mix ehls.doctor                                       # what is set, what is missing
mix ehls.build                                        # the kernels (each checked in simulation), the SoC
                                                      # (a few minutes), AtomVM with the NIFs, the pack
mix ehls.run --seconds 20                             # upload and play (keeps playing)
mix ehls.flash --standalone                           # power on -> the radio
```

The application's settings are in config/config.exs: the target, the module that starts
(`start: FMRadio`; `start: FMDemo` for the scripted run), Gowin's placement and routing (`gowin: [place: 2, route: 2]`,
one that leaves every clock an Fmax margin) and the instances in the FPGA on the host too
(`placement: :fpga`). Where the tools are on this machine (`GOWIN_HOME`, `UART_PORT`,
`ATOMVM_TANG25K`, ...) goes into config/local.exs (not committed) when they are neither found nor
in the environment; `mix ehls.doctor` lists them. `mix ehls.build` builds only what changed
(`--dry-run`: what would run).

The packages can also be worked on in place: point a dependency in mix.exs at a directory
instead of its Hex package (`path: "../ehls_tang25k_riscv", override: true`), and the
dependencies it brings (elixir-hls, ...) the same way if those are to come from directories
too.

## Tests

test/ref/*.sh compare the Elixir functions bit for bit with the Verilog demodulator of
usb-rtl-sdr-tang25k they replace (test/ref/rtl/), the stream functions run on the CPU with a
list: `chan.sh` (channel filter), `disc.sh`
(CORDIC discriminator), `fir.sh` (both FIRs), `mono_out.sh` (de-emphasis), `stereo.sh`
(pilot PLL with its pilot windows, stereo FIR, matrix).

## Hardware

The photo of the Tang shows the RTL-SDR Blog V4 (top) on a USB hub, the USB3300 board right of the Dock,
the two amplifiers (one per channel) and the display with its touch panel.

Tang Primer 25K Dock with a USB3300 ULPI PHY (PMOD J4 / J5), an RTL-SDR (R828D) on it,
MAX98357A I2S amplifiers on J5's free pins (J5-7 LRCLK, J5-8 BCLK, J5-6 DIN) and the 3.5inch
RPi Display (J6, its default). The RTL-SDR works attached directly to the USB3300 or behind one
USB 2.0 hub. The PHY's RESET is left unconnected.

### On the soft USB PHY (no USB3300)

The same source runs with the USB host on ehls_usb_host's soft PHY: its PMOD board on
J4 (the RTL-SDR on it), the amplifiers on one row of J5 (J5-9 LRCLK, J5-7 BCLK, J5-5 DIN), the
display on J6. The wiring comes from the config, e.g. config/local.exs:

```elixir
import Config

config :elixir_hls,
  block_options: [
    {EHLS.USBHost, phy: "soft"},
    {EHLS.I2S, pins: [lrclk: "j5:1", bclk: "j5:2", dout: "j5:3"]}
  ]
```

and in hls.env the soft PHY's clocks, whose margin moves with the placement (they still meet
their constraint), and the placement this build needs (it does not place with the configuration's place 2,
which suits the USB3300 build):

```sh
export EHLS_MARGIN_WAIVE='usbphy_pclk,usbphy_clk60'
export GW_PLACE=3
```

The system clock then keeps 26% of margin. The soft PHY takes about 1000 more LUTs; the SoC fills
the FPGA's CLS to 90% (87% with the USB3300).

### On the KR260

`MIX_TARGET=kr260` builds the same application for the AMD KR260 with Nerves: the demodulator and
the panel are the same source, the board's parts and pins are in config/kr260.exs.

| Part | Where |
|---|---|
| RTL-SDR | a USB port of the board (its own USB controller; the IQ goes straight into the FPGA) |
| Display | the Raspberry Pi header J21, plugged in directly, pin 1 to pin 1, with the power off |
| I2S amplifiers | PMOD1: 3 LRCLK, 5 BCLK, 7 DIN, 9 GND, 11 3.3 V |

Mix fetches `ehls_kr260` and `ehls_nerves` from GitHub. To use local copies, set `EHLS_KR260=/path` and `EHLS_NERVES=/path`.

The KR260 build needs Erlang/OTP 29 on the host, as on the board (with Elixir for OTP 29 and nerves_bootstrap),
Vivado on `PATH` and the CIRCT binaries in `CIRCT_BIN`.

```sh
export MIX_TARGET=kr260
mix deps.get
mix ehls.build                       # the circuits, the bitstream (Vivado)
mix firmware && mix upload nerves.local
```

The radio starts by itself once the board is up (nerves/application.ex). It takes 5% of the FPGA's LUTs.

## License

The source in this repository is Apache-2.0 (see [LICENSE](LICENSE)).

It depends on [`ehls_rtlsdr`](https://hex.pm/packages/ehls_rtlsdr),
a port of librtlsdr, which is GPL-2.0-or-later. A built application (the AVM, or a flash
image with it) contains that package, so it goes out under the GPL-2.0-or-later as a whole.
