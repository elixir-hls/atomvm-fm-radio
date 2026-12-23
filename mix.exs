defmodule AtomVMFMRadio.MixProject do
  use Mix.Project

  @app :atomvm_fm_radio
  @version "0.2.0"

  # one application, two boards: MIX_TARGET=tang25k_riscv (the default), MIX_TARGET=kr260
  def project do
    [app: @app, version: @version, elixir: "~> 1.18", deps: deps()] ++ project(Mix.target())
  end

  # Nerves: FMRadio.Application (nerves/), hw_kernels.erl from mix ehls.build, a release as firmware
  defp project(:kr260) do
    [
      elixirc_paths: ["lib", "nerves"],
      erlc_paths: ["build/gen"],
      archives: [nerves_bootstrap: "~> 1.17"],
      start_permanent: Mix.env() == :prod,
      releases: [
        {@app,
         overwrite: true,
         cookie: "#{@app}_cookie",
         include_erts: &Nerves.Release.erts/0,
         steps: [&Nerves.Release.init/1, :assemble],
         strip_beams: Mix.env() == :prod or [keep: ["Docs"]]}
      ]
    ]
  end

  defp project(_), do: []

  def application, do: application(Mix.target())

  defp application(:kr260), do: [extra_applications: [:logger, :runtime_tools], mod: {FMRadio.Application, []}]
  defp application(_), do: []

  def cli, do: [default_target: :tang25k_riscv, preferred_targets: [test: :host]]

  # a working copy of a package: its variable (EHLS_I2S=/path); else the package of Hex
  defp ehls(name, version, opts \\ []) do
    case System.get_env(String.upcase(Atom.to_string(name))) do
      nil -> {name, version, opts}
      path -> {name, [path: path, override: true] ++ opts}
    end
  end

  defp deps do
    [
      # the parts of both (config :elixir_hls, block_options: has the pins)
      ehls(:ehls_rtlsdr, "~> 0.2"),
      ehls(:ehls_i2s, "~> 0.2"),
      ehls(:ehls_ili9486, "~> 0.2"),

      # the Sipeed Tang Primer 25K, AtomVM: the target (it brings elixir-hls and atomvm-tang25k), the USB host in the FPGA
      ehls(:ehls_tang25k_riscv, "~> 0.4", targets: :tang25k_riscv),
      ehls(:ehls_usb_host, "~> 0.5", targets: :tang25k_riscv),

      # the AMD KR260, Nerves: the target (it brings elixir-hls and its runtime), the system
      ehls(:ehls_kr260, "~> 0.1", targets: :kr260),
      ehls(:ehls_nerves, "~> 0.1", targets: :kr260),
      {:nerves, "~> 1.13", runtime: false, targets: :kr260},
      {:nerves_runtime, "~> 0.13.12", targets: :kr260},
      {:nerves_pack, "~> 0.7.1", targets: :kr260},
      {:shoehorn, "~> 0.9.1", targets: :kr260},
      {:logger_backends, "~> 1.0", targets: :kr260},
      {:ring_logger, "~> 0.11.0", targets: :kr260},
      {:toolshed, "~> 0.5.0", targets: :kr260},
      nerves_system()
    ]
  end

  # NERVES_SYSTEM_KR260: a working copy
  defp nerves_system do
    opts = [runtime: false, targets: :kr260, nerves: [compile: true]]

    case System.get_env("NERVES_SYSTEM_KR260") do
      nil -> {:nerves_system_kr260, [git: "https://github.com/elixir-hls/nerves_system_kr260.git", branch: "usb-sideband"] ++ opts}
      path -> {:nerves_system_kr260, [path: path] ++ opts}
    end
  end
end
