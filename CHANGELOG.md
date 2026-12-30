# Changelog

## 0.3.0 (unreleased)

- On the renamed packages: `ehls_tang25k_riscv`, `ehls_usb_host`, `ehls_rtlsdr`, `ehls_i2s`, `ehls_ili9486`.
- One application for two boards: the Tang Primer 25K (`MIX_TARGET=tang25k_riscv`, the default) and
  the AMD KR260 with Nerves (`MIX_TARGET=kr260`), the blocks and pins in config/<target>.exs. The KR260 needs `ehls_kr260` and `ehls_nerves`, which are not on Hex yet.
- The functions of circuits are `def` with a `@spec` (elixir-hls has no `defhls` any more), and the instances with arguments have one too; the
  circuits are as before.
- The functions of `transform` give a list, `{[y], next}`, as `Stream.transform/3`'s (elixir-hls 0.4); the circuits are as before.

## 0.2.0 (2026-12-21)

On elixir_hls 0.3.0, atomvm_tang25k_hls 0.3.0 and atomvm_tang25k_usb_host 0.4.0, all from Hex.

- The dependencies come from Hex instead of git, the project in the layout of `mix ehls.new`: only
  atomvm_tang25k_hls and the block packages in mix.exs, the blocks picked in the config (#10, #27).
- The radio in elixir-hls' current language: `defhls` / `definstance`, the stages as stream
  functions and transforms, the FIRs with `chunk_every`, the tables with `Enum.at`, gain and stereo
  blend as levels the panel sets (#1, #3, #5, #7, #9, #15).
- Runs on atomvm-tang25k-usb-host's soft USB PHY as well as on the USB3300: `phy: "soft"` and the
  I2S pins in config/local.exs, `GW_PLACE=3` in hls.env (README, "On the soft USB PHY") (#17, #27).
- Gowin place 2, route 2 in the config: margin on every clock of the USB3300 build (the ULPI
  clock +18.6%) (#22).
- README: a built application contains atomvm_tang25k_rtlsdr, a librtlsdr port, and goes out under
  the GPL-2.0-or-later as a whole (#14).

## 0.1.0 (2026-11-03)

The stereo FM radio whose demodulator runs in the FPGA, written in Elixir; the touch panel on the
CPU. test/ref compares the Elixir functions bit for bit with the Verilog they replace.
