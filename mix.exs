defmodule AtomVMFMRadio.MixProject do
  use Mix.Project

  def project do
    [
      app: :atomvm_fm_radio,
      version: "0.2.0",
      elixir: "~> 1.18",
      deps: deps()
    ]
  end

  def application, do: []

  defp deps do
    [
      # the target, the Tang Primer 25K: it brings elixir-hls and atomvm-tang25k
      {:ehls_tang25k_riscv, "~> 0.4"},
      # the block packages (each a block of the SoC; config :elixir_hls, blocks: picks among them); the RTL-SDR brings
      # the USB host
      {:ehls_rtlsdr, "~> 0.2"},
      {:ehls_i2s, "~> 0.2"},
      {:ehls_ili9486, "~> 0.2"}
    ]
  end
end
