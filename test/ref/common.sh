# Sourced by the reference tests (test/ref/*.sh): the application (APP), the reference RTL (RTL:
# the Verilog of usb-rtl-sdr-tang25k the Elixir functions are compared with) and
# beams <dir> <file.ex>...: the application as Mix builds it (its board's configuration names the
# blocks), and those of the files that are not in lib/.
APP=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
RTL=$APP/test/ref/rtl
beams() {
    local dir=$1 log f; shift
    (
        cd "$APP"
        log=$dir/../compile.log
        mix compile > "$log" 2>&1 || { cat "$log"; exit 1; }
        cp "_build/${MIX_TARGET:-tang25k_riscv}_${MIX_ENV:-dev}"/lib/*/ebin/*.beam "$dir/"
        for f in "$@"; do
            case "$f" in "$APP"/lib/*) ;; *) elixirc -pa "$dir" -o "$dir" "$f" > "$log" 2>&1 || { cat "$log"; exit 1; } ;; esac
        done
    )
}
