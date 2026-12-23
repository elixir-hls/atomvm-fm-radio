import Config

# the board, the Sipeed Tang Primer 25K (ehls_tang25k_riscv); FMRadio.start/0 runs on it (FMDemo: the scripted run)
config :elixir_hls, target: :tang25k_riscv, start: FMRadio

# the placement and routing that leave both builds a margin (sweep_soc.sh): the USB3300 one 18.6% (the ULPI clock), the
# soft PHY one 8.0% (the system clock); with fuller packages (CLS 97%) the soft PHY build did not route with place 1,
# route 2
config :elixir_hls, gowin: [place: 2, route: 2]

# the instances in the FPGA on the host too (mix compile, mix test): the radio's source and sink, usb_bulk_in and
# i2s_out, are blocks of the SoC and have no CPU version
config :elixir_hls, placement: :fpga

# this machine's paths (GOWIN_HOME, UART_PORT, ATOMVM_TANG25K, CIRCT_BIN; mix ehls.doctor lists them), kept out of
# git: config :elixir_hls, gowin_home: "~/Gowin_V1.9.11.03_Education", ...
if File.exists?(Path.join(__DIR__, "local.exs")), do: import_config("local.exs")
