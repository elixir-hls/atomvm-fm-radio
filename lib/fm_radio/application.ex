defmodule FMRadio.Application do
  @moduledoc """
  The radio where OTP starts the application, on a board with Nerves: the circuits into the FPGA, then
  `FMRadio.start/0` in a process of its own. (On AtomVM the VM runs `FMRadio.start/0` itself, `start:` in the config.)
  """
  use Application

  # (Mix is not on the board)
  @target Mix.target()

  @impl true
  def start(_type, _args),
    do: Supervisor.start_link(children(@target), strategy: :rest_for_one, max_restarts: 10, max_seconds: 60, name: FMRadio.Supervisor)

  defp children(:kr260) do
    [
      {EHLS.Nerves.FPGA, otp_app: :atomvm_fm_radio},
      Supervisor.child_spec({Task, &FMRadio.start/0}, restart: :permanent)
    ]
  end

  defp children(_), do: []
end
