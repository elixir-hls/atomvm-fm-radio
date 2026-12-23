import Config

# the Sipeed Tang Primer 25K, AtomVM (ehls_tang25k_riscv); FMRadio.start/0 runs on it (FMDemo: the scripted run)
config :elixir_hls,
  target: :tang25k_riscv,
  start: FMRadio,
  # the USB host in the FPGA on a USB3300 (PMOD J4 / J5), I2S on J5's free pins beside it, the display on J6; on the soft
  # USB PHY local.exs moves them (README)
  block_options: [
    {EHLS.USBHost, []},
    {EHLS.I2S, pins: [lrclk: "j5:2", bclk: "j5:6", dout: "j5:7"]},
    {EHLS.ILI9486, []}
  ]

# the placement and routing that leave both builds a margin (sweep_soc.sh): the USB3300 one 18.6% (the ULPI clock), the
# soft PHY one 8.0% (the system clock); with fuller packages (CLS 97%) the soft PHY build did not route with place 1,
# route 2
config :elixir_hls, gowin: [place: 2, route: 2]
