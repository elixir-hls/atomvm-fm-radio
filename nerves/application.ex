defmodule FMRadio.Application do
  @moduledoc """
  The radio where OTP starts the application, on a board with Nerves: the circuits into the FPGA, then
  `FMRadio.start/0` in a process of its own. (On AtomVM the VM runs `FMRadio.start/0` itself, `start:` in the config.)
  """
  use Application

  @impl true
  def start(_type, _args) do
    children = [
      {EHLS.Nerves.FPGA, otp_app: :elixir_hls_fm_radio},
      Supervisor.child_spec({Task, &FMRadio.start/0}, restart: :permanent)
    ]

    Supervisor.start_link(children, strategy: :rest_for_one, max_restarts: 10, max_seconds: 60, name: FMRadio.Supervisor)
  end
end
