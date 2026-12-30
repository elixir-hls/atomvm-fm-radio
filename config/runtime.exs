import Config

# Nerves: the log into RingLogger (RingLogger.tail/1)
if config_target() == :kr260 do
  Application.ensure_all_started(:logger_backends)
  LoggerBackends.add(RingLogger)
end
