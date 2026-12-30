defmodule ElixirHLSFMRadio.MixProject do
  use Mix.Project

  @app :elixir_hls_fm_radio
  @version "0.3.0"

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

  def cli, do: [default_target: :tang25k_riscv]

  # a working copy of a package: its variable (EHLS_BLOCKS_PATH=/path); else the package of Hex
  defp ehls(name, version, opts \\ []) do
    # EHLS_BLOCKS already names the list of packages for the board scripts.
    var = if name == :ehls_blocks, do: "EHLS_BLOCKS_PATH", else: String.upcase(Atom.to_string(name))
    case System.get_env(var) do
      nil -> {name, version, opts}
      path -> {name, [path: path, override: true] ++ opts}
    end
  end

  defp github_dep(name) do
    case System.get_env(String.upcase(Atom.to_string(name))) do
      nil -> {name, git: "https://github.com/elixir-hls/#{name}.git", branch: "main"}
      path -> {name, path: path, override: true}
    end
  end

  defp deps do
    # the parts of both (config :elixir_hls, block_options: has the pins)
    [ehls(:ehls_rtlsdr, "~> 0.2"), ehls(:ehls_blocks, "~> 0.2.0")] ++ deps(Mix.target())
  end

  # the AMD KR260, Nerves: the target (it brings elixir-hls and its runtime), the system. Named for this board alone, not
  # with `targets:`, as mix deps.get fetches what every target has, and ehls_kr260 and ehls_nerves are not on Hex yet
  defp deps(:kr260) do
    [
      github_dep(:ehls_kr260),
      github_dep(:ehls_nerves),
      {:nerves, "~> 1.13", runtime: false},
      {:nerves_runtime, "~> 0.13.12"},
      {:nerves_pack, "~> 0.7.1"},
      {:shoehorn, "~> 0.9.1"},
      {:logger_backends, "~> 1.0"},
      {:ring_logger, "~> 0.11.0"},
      {:toolshed, "~> 0.5.0"},
      nerves_system()
    ]
  end

  # the Sipeed Tang Primer 25K, AtomVM: the target (it brings elixir-hls and atomvm-tang25k), the USB host in the FPGA
  defp deps(_), do: [ehls(:ehls_tang25k_riscv, "~> 0.4"), ehls(:ehls_usb_host, "~> 0.5")]

  # NERVES_SYSTEM_KR260: a working copy
  defp nerves_system do
    opts = [runtime: false, nerves: [compile: true]]

    case System.get_env("NERVES_SYSTEM_KR260") do
      nil -> {:nerves_system_kr260, [git: "https://github.com/elixir-hls/nerves_system_kr260.git", branch: "usb-sideband"] ++ opts}
      path -> {:nerves_system_kr260, [path: path] ++ opts}
    end
  end
end
