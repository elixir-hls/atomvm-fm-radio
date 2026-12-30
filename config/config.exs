import Config

# the instances in the FPGA on the host too (test/ref): the radio's source and sink, usb_bulk_in and i2s_out, are
# blocks of the SoC and have no CPU version
config :elixir_hls, placement: :fpga

# the board (MIX_TARGET): its parts and their pins
import_config "#{Mix.target()}.exs"

# this machine's paths (GOWIN_HOME, UART_PORT, ATOMVM_TANG25K, CIRCT_BIN; mix ehls.doctor lists them), kept out of
# git: config :elixir_hls, gowin_home: "~/Gowin_V1.9.11.03_Education", ...
if File.exists?(Path.join(__DIR__, "local.exs")), do: import_config("local.exs")
