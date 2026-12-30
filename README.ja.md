# elixir-hls-fm-radio

[English](README.md) | 日本語

Elixir で書いた、FM ステレオ放送の受信機です。FPGA の中の復調器から、CPU で動くタッチパネルの画面まで、
Elixir で書いています。**同じ Elixir のコードが、CPU も FPGA のメーカーも違う 2 つのボードで動きます。**

<table>
<tr>
<td width="41%"><img src="docs/images/fm_radio.jpg" alt="Tang Primer 25K の受信機: RTL-SDR、USB ハブ、Dock、USB3300（ULPI）のボード、2 つの I2S アンプ、3.5 インチの液晶"></td>
<td width="59%"><img src="docs/images/fm_radio_kr260.jpg" alt="KR260 の受信機: USB ポートの RTL-SDR、PMOD1 の 2 つの I2S アンプ、Raspberry Pi 用ヘッダーの 3.5 インチの液晶"></td>
</tr>
<tr>
<td align="center"><b>Sipeed Tang Primer 25K</b><br>Gowin の FPGA、RISC-V、AtomVM</td>
<td align="center"><b>AMD KR260</b><br>AMD の FPGA、Arm、Nerves</td>
</tr>
</table>

復調器、ステレオの混ぜ具合の制御、操作パネルは [lib/](lib) にあり、どちらのボードでも、このファイルを
そのまま使います。ボードは、ビルドするときに `MIX_TARGET` で選びます。

```sh
MIX_TARGET=tang25k_riscv mix ehls.build    # 既定
MIX_TARGET=kr260 mix ehls.build
```

| | Tang Primer 25K | KR260 |
|---|---|---|
| FPGA | Gowin GW5A-25 | AMD Zynq UltraScale+（Kria K26） |
| CPU | RISC-V（VexRiscv）。FPGA の中の回路 | Arm Cortex-A53 が 4 コア。FPGA の隣にある |
| Elixir が動く場所 | AtomVM（Zephyr） | Erlang VM（Nerves、Linux） |
| RTL-SDR をつなぐ USB | FPGA の中の USB ホスト | ボードの USB ポート。データは直接 FPGA に入る |
| 使う FPGA のロジック | 65%（ソフト USB PHY のとき） | 5% |
| FPGA のツール | Gowin IDE | Vivado |
| 部品とピンの設定 | [config/tang25k_riscv.exs](config/tang25k_riscv.exs) | [config/kr260.exs](config/kr260.exs) |

ボードごとに違うものは、lib/ の外にあります。ボードの設定、[mix.exs](mix.exs) に書いたボード用のパッケージ、
それに KR260 では、Nerves が起動に使うファイル（[nerves/](nerves)、rel/、rootfs_overlay/）です。
USB ホストの違いなどは、パッケージが吸収します。

どちらのボードでも、RTL-SDR から来る IQ のデータは、CPU を通らずに、復調器から I2S のアンプまで
流れます。その間、CPU の上では、Elixir のプログラムがタッチパネルの画面を動かします。

この受信機は、FPGA を使うシステムの全体を Elixir で書くための開発環境
[elixir-hls](https://github.com/elixir-hls/elixir-hls)（EHLS）と、次のパッケージで作っています。
[ehls_tang25k_riscv](https://github.com/elixir-hls/ehls_tang25k_riscv)（Tang 用）、
[ehls_usb_host](https://github.com/elixir-hls/ehls_usb_host)（Tang の USB ホスト）、
[ehls_rtlsdr](https://github.com/elixir-hls/ehls_rtlsdr)、
[ehls_blocks](https://github.com/elixir-hls/ehls_blocks)（I2S と ILI9486）。
KR260 版では [ehls_kr260](https://github.com/elixir-hls/ehls_kr260) と
[ehls_nerves](https://github.com/elixir-hls/ehls_nerves) も使います。

## コード

```elixir
use EHLS, blocks: :config, peripherals: [:lcd]   # ブロックとピンはボードごとの設定（config/tang25k_riscv.exs、config/kr260.exs）
import EHLS.Stream

# 復調器を 4 つのストリーム関数に分けて（lib/fm_radio.ex）、|> でつなぐ
@spec channel(stream(u16)) :: stream(u16)                             # チャネルフィルタ
def channel(iq) do
  iq |> chunk_every(31, 1, :discard) |> map(&chan_tap/1)
end

@spec discriminator(stream(u16)) :: stream(s16)                       # CORDIC で位相を求め、その差分で FM を復調
def discriminator(iq) do
  iq |> map(&phase/1) |> transform(0, &phase_step/2)
end

@spec mpx(stream(s16)) :: stream(s18)                                 # FIR で 1/4 に間引く: 240 kS/s の MPX
def mpx(d) do
  d |> chunk_every(32, 4, :discard) |> map(&mpx_tap/1)
end

@spec locked(stream(s18)) :: stream({{s18, s20}, {u8, s16, s16}})
def locked(x) do
  x |> transform({0, 0, 0, 0, 0, 0, 0, 0}, &pilot_pll/2)              # 19 kHz のパイロットの PLL: {MPX, L-R の取り出し} と、最後のパイロットの窓
end

@spec stereo(stream({s18, s20}), u9) :: stream(u32)                   # blend: 0 でモノラル、256 でステレオ
def stereo(xm, blend) do
  xm
  |> chunk_every(225, 5, :discard) |> map(&stereo_tap/1)              # FIR で 1/5 に間引く: 48 kHz の {L+R, L-R}
  |> transform({0, 0, 0}, &stereo_out(&1, &2, blend))                # ステレオの混ぜ具合、マトリクス、デエンファシス -> {R, L}
end

@spec gain_hw(u9) :: u9
definstance gain_hw(g), initial: 6 do                          # 再生中に CPU が変える値:
  g                                                                   # ラジオの関数が読むレベル
end

@spec blend_hw(u9) :: u9
definstance blend_hw(b), initial: 256 do
  b
end

definstance radio do
  locked = usb_bulk_in() |> transform({0, 0}, &iq_pair/2) |> channel() |> discriminator() |> mpx() |> locked()   # IQ のバイト → 周波数 → MPX → パイロットの PLL
  locked |> map(&window/1) |> hold(:pilot)                            # FMRadio.pilot() で読む

  frames = locked |> map(&channels/1) |> stereo(blend_hw(:value))
  frames |> transform(0, &level/2) |> hold(:level)                    # ピークのレベル、radio(:value, :level) で読む
  frames |> map(&volume(&1, gain_hw(:value))) |> i2s_out()            # 音量
end
```

`FMRadio.start` は、起動の周波数（lib/fm_radio.ex の `@freq`。関東の NHK-FM の 82.5 MHz）で
受信を始め、3.5 インチの液晶に操作パネル（lib/fm_panel.ex。1 つのプロセス）を出します。

```
  82.5 MHz                     STEREO
                               NHK-FM        局名（関東の局の一覧にあるとき）
  VOL 4   LVL -18dB  SN 52dB                 音量 0〜15（3 dB 刻み、起動時は 4）、ピークのレベル、パイロットとノイズの比
 [ -1.0 ] [ -0.1 ] [ +0.1 ] [ +1.0 ]         選局、MHz（76.0〜95.0。端で反対側に戻る）
 [ VOL- ] [ VOL+ ] [ <ST  ] [  ST> ]         音量、一覧の前の局 / 次の局
```

選局と音量のボタンは、押し続けると繰り返します。ステレオの混ぜ具合は、usb-rtl-sdr-tang25k と
同じ方法で、パイロットに合わせて変えます（FMStereo）。パイロットの PLL が、68 ms の窓ごとに
パイロットを測ります。直近の 32 窓での、パイロットの大きさと、その直交成分のばらつきの比
（パイロットとノイズの比。画面の SN）から、L-R をどれだけ混ぜるかを決めます。36 dB 以下では
モノラル、44 dB 以上では完全なステレオで、その間は直線的に変わります。混ぜる量は速く増え、
ゆっくり減ります。混ぜる量が半分以上のとき、画面に STEREO と出ます。

画面は、変わったところだけを描き直し、状態の行は、多くても 1 秒に 1 回だけ更新します。IQ の
データが 1 秒止まると、パネルが RTL-SDR を開き直します。`FMDemo` は、決まった手順で動かす版です
（モノラルとステレオの切り替え、2 つの周波数、32 秒）。

コンソールからラジオを操作する例です。

```elixir
FMRadio.gain_hw(16)                 # 音量
FMRadio.blend_hw(0)                 # モノラル（256 でステレオ）
FMRadio.radio(:value, :level)       # ピークのレベル
FMRadio.pilot()                     # 最後のパイロットの窓: {番号, パイロットの I, パイロットの Q}
RTLSDR.tune(80_000_000)             # 別の局に切り替える
```

## ビルドと実行

ここでは Tang での手順を説明します。KR260 については、[KR260 で動かす](#kr260-で動かす)を見てください。

先に入れておくものです（詳しくは、atomvm-tang25k と elixir-hls の README にあります）。

- Sipeed Tang Primer 25K と Dock、SDRAM のモジュール、[ハードウェア](#ハードウェア)の部品
- Elixir 1.18 以降、Erlang/OTP（28.3 で確かめています）、rebar3、gperf、cmake、ninja、python3
- Icarus Verilog（iverilog。12.0 で確かめています。ビルドのときに、どのカーネルもシミュレーションで
  確かめるのに使います）。Ubuntu / Debian では `sudo apt install iverilog`、macOS では
  `brew install icarus-verilog` で入ります。
- Gowin IDE（V1.9.11.03 Education で開発しました）。そのディレクトリを `GOWIN_HOME` に設定します。
- CIRCT 1.160.0 の配布バイナリ。そのディレクトリを `CIRCT_BIN` に設定します。
- Zephyr v4.4.2 の作業場所（`ZEPHYR_WORKSPACE`。既定は `~/zephyrproject`）と Zephyr SDK 1.0.1
- openFPGALoader 1.1.1 以降と、ボードの UART のための `ftdi_sio`

それ以外は Mix がそろえます。`mix deps.get` で、ターゲット（ehls_tang25k_riscv）、elixir-hls、
atomvm-tang25k、4 つの部品のパッケージが、mix.lock に記録された版で Hex から deps/ に入ります。

```sh
git clone https://github.com/elixir-hls/elixir-hls-fm-radio.git && cd elixir-hls-fm-radio
mix deps.get
mix ehls.setup                                        # マシンに一度だけ: 土台の LiteX、AtomVM、ホストの道具
                                                      # （~/.cache/ehls に。数十分）

mix ehls.doctor                                       # 設定されているもの、足りないもの
mix ehls.build                                        # カーネル（どれもシミュレーションで確かめる）、SoC
                                                      # （数分）、NIF を含む AtomVM、パック
mix ehls.run --seconds 20                             # アップロードして受信する（そのまま鳴り続ける）
mix ehls.flash --standalone                           # 単独で起動: 電源を入れると受信機になる
```

アプリケーションの設定は config/config.exs にあります。ターゲット、起動するモジュール
（`start: FMRadio`。台本どおりに動かすときは `start: FMDemo`）、Gowin の配置と配線（`gowin: [place: 2, route: 2]`。
どのクロックにも Fmax の余裕が残るもの）、ホストでもインスタンスを FPGA に置くこと（`placement: :fpga`）です。
このマシンでの道具の場所（`GOWIN_HOME`、`UART_PORT`、`ATOMVM_TANG25K` など）は、見つからず環境変数にも
ないときに config/local.exs（コミットしない）に書きます。`mix ehls.doctor` が一覧を出します。
`mix ehls.build` は変わったところだけをビルドします（`--dry-run` で、何が動くかを表示）。

部品のパッケージを手元で直しながら使うときは、mix.exs の依存先を、Hex のパッケージの代わりに、
手元のディレクトリに向けます（`path: "../ehls_tang25k_riscv", override: true`）。依存先の
依存先（elixir-hls など）も手元のものを使うなら、それも同じように書きます。

## 試験

test/ref/*.sh は、Elixir の関数を、それが置き換えた usb-rtl-sdr-tang25k の Verilog の復調器
（test/ref/rtl/）と、ビット単位で比べます。ストリーム関数は CPU でリストを通します。`chan.sh`（チャネルフィルタ）、`disc.sh`（CORDIC の
弁別器）、`fir.sh`（2 つの FIR）、`mono_out.sh`（デエンファシス）、`stereo.sh`（パイロットの PLL と
パイロットの測定、ステレオの FIR、マトリクス）です。

## ハードウェア

Tang の写真では、上が RTL-SDR Blog V4 で、USB ハブにつながっています。Dock の右にあるのが USB3300 のボードです。
I2S アンプは左右に 1 つずつあり、手前にタッチパネル付きの液晶があります。

Tang Primer 25K の Dock に、USB3300 の ULPI の PHY（PMOD J4 / J5）、その先の RTL-SDR（R828D）、
MAX98357A の I2S アンプ（J5）、3.5 インチの RPi Display（J6）をつなぎます。ピンは、各パッケージの
既定のものです（それぞれの README を見てください）。RTL-SDR は、USB3300 に直接つないでも、
USB 2.0 のハブを 1 段はさんでも動きます。PHY の RESET はつなぎません。

### KR260 で動かす

同じアプリが、Nerves を使って AMD KR260 でも動きます。復調器とパネルのソースは共通で、ボードごとの部品とピンは
config/kr260.exs にあります。

| 部品 | つなぐ場所 |
|---|---|
| RTL-SDR | ボードの USB ポート（IQ は CPU を通らずに FPGA に入る） |
| 液晶 | Raspberry Pi 用のヘッダー J21 に直接挿す（1 番ピンどうしを合わせ、電源を切って） |
| I2S アンプ | PMOD1: 3 LRCLK、5 BCLK、7 DIN、9 GND、11 3.3 V |

Mix は `ehls_kr260` と `ehls_nerves` を GitHub から取得します。手元の作業コピーを使う場合は、`EHLS_KR260=/path EHLS_NERVES=/path` で指定します。

KR260 版のビルドには、ボードと同じ Erlang/OTP 29 をホストにも使います（OTP 29 向けの Elixir と nerves_bootstrap）。
Vivado を `PATH` に、CIRCT のバイナリの場所を `CIRCT_BIN` に指定してください。

```sh
export MIX_TARGET=kr260
mix deps.get
mix ehls.build                       # 回路とビットストリーム（Vivado）
mix firmware && mix upload nerves.local
```

ボードが起動すると、受信も自動で始まります（nerves/application.ex）。使うのは FPGA の LUT の 5% です。

## ライセンス

このリポジトリのソースは Apache-2.0 です（[LICENSE](LICENSE) を参照）。

依存している [`ehls_rtlsdr`](https://hex.pm/packages/ehls_rtlsdr) は
librtlsdr の移植で、GPL-2.0-or-later です。ビルドしたアプリ（AVM や、それを含むフラッシュの
イメージ）にはこのパッケージが入るので、配るときは全体を GPL-2.0-or-later として扱ってください。
