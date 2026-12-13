# Two-Zybo DAQ demo: shared clock, TCP readout into RCDAQ

Working spec, started 2026-11-22.
Goal: two Zybo boards make up data on a common clock, each serves its data over
TCP from PetaLinux, RCDAQ collects both and the streams can be combined by
timestamp. The board-side server should carry over to the ZCU106 boards
unchanged, only the part that reads from the firmware is board specific.

Items marked **(check)** are assumptions not yet verified.

## 1. Overview

```
 trigger (internal pulser / Pmod / button)
        |
 +------v---------------+   HDMI cable    +----------------------+
 | Zybo A  (provider)   |  clk  = 125 MHz | Zybo B  (consumer)   |
 |  MMCM <- sysclk 125  |  d0   = SYNC    |  MMCM <- HDMI RX clk |
 |  ts counter, events  |  d1   = TRIGGER |  ts counter, events  |
 |  PetaLinux server    |---------------->|  PetaLinux server    |
 +----------+-----------+                 +-----------+----------+
            | TCP                                     | TCP
            +-------------------+---------------------+
                                |
                     RCDAQ, one device per board
```

- Both boards run their timestamp counter and event logic on the same 125 MHz clock.
- The PS, AXI and Linux side of each board stays on its own clock. The data crosses
  into the AXI clock domain through an asynchronous FIFO.
- Each board is a TCP server. RCDAQ is the only client and opens one connection per
  board and run.

## 2. Clock, sync and trigger over HDMI

Pins from the Digilent master XDC, the same on Z7-10 and Z7-20:

| Signal    | Provider: HDMI TX            | Consumer: HDMI RX                 |
|-----------|------------------------------|-----------------------------------|
| clock     | `hdmi_tx_clk_p/n` H16/H17    | `hdmi_rx_clk_p/n` U18/U19 (MRCC)  |
| SYNC      | `hdmi_tx_p/n[0]`             | `hdmi_rx_p/n[0]`                  |
| TRIGGER   | `hdmi_tx_p/n[1]`             | `hdmi_rx_p/n[1]`                  |
| spare     | `hdmi_tx_p/n[2]`             | `hdmi_rx_p/n[2]`                  |

- IOSTANDARD is `TMDS_33` on both ends. TMDS needs 50 ohm pull-ups to 3.3 V at the
  receiver. **(check)** the Zybo HDMI RX schematic for them; Digilent's dvi2rgb core
  works on this connector, so they are most likely there.
- The provider drives the clock out through an ODDR (D1=1, D2=0) into an OBUFDS. It does
  not drive the clock net directly.
- The consumer passes the received clock through an IBUFDS into the MMCM.
- The other direction (consumer TX to provider RX) is unused for now. A second cable
  could later carry BUSY back to the provider.

**Role selection** (one bitstream if both boards are Z7-20):
- MMCME2 `CLKIN1` = sysclk (K17, 125 MHz), `CLKIN2` = HDMI RX clock, `CLKINSEL` = SW3.
  The provider's clock comes from its own sysclk, the consumer's from the cable.
- The switch is read at reset. A change of the switch resets the MMCM.
- The provider forwards 125 MHz, so both MMCM inputs have the same frequency and the
  MMCM settings are identical in both roles.
- With a Z7-10 as consumer: the same VHDL is built twice, once for each part. The role
  can still come from the switch.
- The provider's HDMI TX must be running before the consumer configures. Otherwise
  the consumer waits for MMCM `locked`.

**SYNC:** a single-clock pulse that zeroes the timestamp counter on both boards.
- The provider issues it when it receives START, applies it to its own counter at once
  and forwards it over d0. The consumer's counter is zeroed L clocks later (L = cable
  and I/O latency). There is no delay or phase correction in the firmware: the real
  system will always have such offsets, so they are measured and corrected offline
  (section 6, end).
- The consumer must already be armed by then. So RCDAQ must start the consumer(s)
  before the provider: the consumer devices are defined first in the RCDAQ setup.
  **(check)** that RCDAQ calls `init()` in the order the devices were defined.
- Each board flags whether it has seen a SYNC since START (DATA frame flags, ACK).

**TRIGGER:** each board stamps a trigger when it sees it; nothing is compensated in
the firmware. Sources per board (TRIG_SRC mask): buttons, Pmod JE1, internal pulser
(fixed period or pseudo-random), soft trigger, and on the consumer also HDMI d1.
Three scenarios:

1. **Trigger over HDMI.** The provider's trigger (any of its sources) is forwarded over
   d1. SYNC and TRIGGER take the same path, so the latency L cancels to first order:
   both boards give nearly the same timestamp for the same trigger. What remains is
   the skew between d0 and d1 and where each is sampled, expected 0 or ±1 clock.
2. **Selective triggers.** As 1, but the provider decides per trigger where it goes:
   - a "local" and a "forward" enable bit,
   - for each path an optional prescale or random-drop fraction (LFSR against a
     threshold), so the two event streams differ in a controlled way,
   - the consumer can also trigger on its own sources (its pulser, buttons, JE1).
   The event numbers on the two boards then differ; only the timestamp matches events.
3. **External pulse on both Pmods.** A pulse generator (the scope's generator output)
   goes to JE1 on both boards with equal cable lengths; HDMI carries only clock and SYNC.
   The trigger reaches both boards at the same time, but the consumer's counter was
   zeroed L clocks late, so its timestamp is about L lower: this scenario shows L
   directly. Each board catches the pulse through its own synchronizer (2 flip-flops,
   edge detect), which adds ±1 clock per board.
   - The pulse: 0 to 3.3 V (JE1 is LVCMOS33, no protection), at least ~20 ns wide.
     A 50 ohm generator setting into the high-impedance input doubles the amplitude.
   - Needs a firmware change: today buttons, JE1 and the pulser act only on the clock
     master (docs/registers.md).

The offset between the boards is constant within a run but can change at every power
cycle or MMCM relock (the lock phase against the incoming data differs), so it is found
per run offline. If d0 or d1 happens to be sampled near its edge, the offset can flip
between two neighbouring values within a run, so the matching uses a window of ±1 to 2
clocks.

## 3. Firmware per board (PL)

Shared-clock domain (125 MHz from the MMCM):
- 64-bit timestamp counter, zeroed by SYNC.
- The trigger takes a snapshot of the counter. With it go the event number (32 bit,
  zeroed at START) and a made-up payload: N words of a counter pattern or LFSR, plus
  the board ID, so the decoding can be checked.
- This goes out as an AXI-Stream with TLAST at the end of each event.
- If the FIFO is full: the event is dropped and a drop counter incremented, never stalls
  the trigger logic. The next event that does get through carries a "drops before this
  event" flag.

Crossing into the AXI clock domain:
- AXI-Stream data FIFO with independent clocks, into an AXI-Stream FIFO (`axi_fifo_mm_s`)
  on M_AXI_GP0.
- Plus a small AXI-Lite register block:
  - control: enable, FIFO clear, counter clear, trigger source mask, pulser period,
    trigger routing on the provider (local/forward enable, prescale or drop fraction
    per path)
  - status: role, MMCM locked, SYNC seen
  - counters: triggers seen, events written, events dropped
  - firmware version, board ID

Zybo specifics (from earlier work): every PL design loaded under Linux must contain the
PS7 block (without it the FIQ lines into the ARM cores are not tied off and Linux hangs),
and must drive E17 (`eth_rst_b`) high.

Data rate: GP0 plus the AXI-Stream FIFO is good for some tens of MB/s, plenty for the
demo. The ZCU106 version will use DMA. That changes only the source backend in the
server (section 5).

## 4. TCP protocol

- Default port 5555; it can be set on the server's command line.
- **Byte order: little-endian throughout**, not network byte order. Zynq ARM, ZynqMP
  aarch64 and x86 are all little-endian, so neither side converts. The magic word shows
  it if that ever breaks.
- All payload lengths are a multiple of 4 bytes, which keeps the packing into RCDAQ
  32-bit words simple.

### 4.1 Message header (16 bytes, every message, both directions)

| Offset | Type   | Field    | Meaning                                         |
|-------:|--------|----------|-------------------------------------------------|
| 0      | u32    | magic    | 0x5A444151                                      |
| 4      | u16    | version  | protocol version, 2 (1 had run number and board id in front of the DATA payload) |
| 6      | u16    | type     | message type, see 4.2                           |
| 8      | u32    | length   | payload bytes after this header, multiple of 4  |
| 12     | u32    | seq      | per-direction message counter, from 0 per connection |

Receiver rules:
- Wrong magic or version → protocol error, close the connection.
- length > agreed maximum (e.g. 1 MB) → protocol error. On the RCDAQ side the limit
  is `max_length()`.
- A gap in seq → protocol error. Over TCP this cannot happen unless one side has a bug.

### 4.2 Message types

RCDAQ → board:

| Type   | Name  | Payload                        |
|--------|-------|--------------------------------|
| 0x0001 | START | u32 run number, u32 flags (0)  |
| 0x0002 | STOP  | none                           |

Board → RCDAQ:

| Type   | Name  | Payload |
|--------|-------|---------|
| 0x8001 | ACK   | u32 run number (echo), u32 board ID, u32 firmware version, u32 status bits (bit0 role: 1 = provider, bit1 MMCM locked) |
| 0x8002 | ERROR | u32 code, then text padded with NULs to a multiple of 4 |
| 0x8010 | DATA  | see 4.3 |
| 0x8003 | END   | u32 run number, u32 reserved, u64 triggers seen, u64 events sent, u64 events dropped |

Type numbers 0x0003-0x00FF and 0x8004-0x80FF are kept free for later commands, e.g. a
STATUS query.

RCDAQ does not configure the board: as in the H2GCROC3 plugin, `init()` only starts the
data flow and `endrun()` ends it. The board is set up beforehand, outside RCDAQ (trigger
sources, pulser rate: `zdaq_dump` on the board, later also a networked setup utility in this
repo, separate from RCDAQ), and the
run uses what it finds.

### 4.3 DATA payload (one frame = one trigger = one RCDAQ event)

The payload is the firmware event, unchanged. The board software adds nothing, so it
can be written straight to memory (later: DMA on the ZCU106).

| Offset | Type   | Field                                                  |
|-------:|--------|--------------------------------------------------------|
| 0      | u32    | length of the whole event in bytes (32)                |
| 4      | u32    | board ID (switches)                                    |
| 8      | u64    | timestamp, 125 MHz ticks (low word first)              |
| 16     | u32    | packet counter = trigger number (a drop leaves a gap)  |
| 20     | u32[3] | tags 0xFEEDC0DE, 0xDECAFBAD, 0xF0F0F0F0                |

There is no run number in the event: RCDAQ keeps it, so it can't contradict a second
copy on the board. The firmware event carries its own length, so a later firmware with
more data words needs no protocol change. Drops are not flagged per event; they show as gaps in the
packet counter, and END reports the total.

### 4.4 Sequence

```
RCDAQ                                board
  |-- connect ------------------------>|  (init / begin-run; fail -> begin-run fails)
  |-- START(run) --------------------->|  board: FIFO clear, counters clear, enable, (provider: SYNC)
  |<---------------- [stale bytes?] ---|  RCDAQ discards everything up to the ACK
  |<------------------------- ACK -----|
  |<------------------------ DATA -----|  idle loop: select() 2 s, put_data() reads one frame
  |<------------------------ DATA -----|
  |-- STOP --------------------------->|  (endrun) board: disable, send what is in the FIFO
  |<-------------------- DATA... ------|  RCDAQ drains and discards
  |<------------------------- END -----|  counts; RCDAQ prints them / logs lost events
  |-- close -------------------------->|
```

Error cases:
- **The connection drops in a run:** the board disables, clears its FIFO and goes back
  to listening. RCDAQ sees `recv()` = 0 or an error, and marks the device broken with a
  message.
- **A second connection arrives:** it replaces the first. The old connection is closed
  and an active run is stopped. This is how the board recovers after RCDAQ crashes and
  leaves a stale connection.
- **No ACK within 2 s of START:** `init()` returns an error and begin-run fails.
- Both sides set TCP keepalive (idle 5 s, interval 1 s, count 3), so a dead peer is
  noticed within about 10 s.

## 5. Board-side server (PetaLinux, carries over to ZCU106)

- One plain C++ program, single-threaded, with a `poll()` loop over the listening
  socket, the client socket and the data source. POSIX only, no Xilinx libraries, so
  it builds for Zynq (armhf), ZynqMP (aarch64) and x86.
- States: IDLE (no client), CONNECTED, RUNNING.
- **Data source interface**, the only board-specific part:
  ```
  class DataSource
  {
  public:
      virtual int  fd() const = 0;                  // for poll(), -1 if timer driven
      virtual int  start(uint32_t run) = 0;         // clear FIFO + counters, enable
      virtual int  stop() = 0;                      // disable
      virtual int  read_event(std::vector<uint32_t> &ev) = 0;   // one event, 0 = none
      virtual void counts(uint64_t &trig, uint64_t &sent, uint64_t &dropped) = 0;
      virtual ~DataSource() = default;
  };
  ```
  - `SimSource`: pure software generator with a timer and the same frame format. With
    it, the server and the RCDAQ plugin can be tested on a Linux PC before there is any
    firmware.
  - `AxisFifoSource`: the Zybo PL. It reads events from the AXI-Stream FIFO, either
    through the kernel's `axis-fifo` driver, where `read()` returns one TLAST-delimited
    packet, or through UIO + mmap. **(check)** that `axis-fifo` (staging,
    `CONFIG_XIL_AXIS_FIFO`) is in the PetaLinux 2024.2 kernel; otherwise UIO. Control
    and status registers go through UIO + mmap.
  - `DmaSource`: later, for the ZCU106, with whatever the ZCU106 firmware provides.
- Sending: a blocking `send()` with `SO_SNDTIMEO`. While RCDAQ is slow, the server
  waits, the PL FIFO fills, and the firmware drops and counts. That is the intended
  behaviour, and END reports it.
- Command line: `--port`, `--board-id` (default: from the PL register), `--source sim|axis`.
- Started at boot as a service. **(check)** whether our PetaLinux image uses sysvinit
  (the PetaLinux default) or systemd.
- C++ standard: C++20 is fine here. The PetaLinux 2024.2 toolchain is gcc 13
  **(check)**. Built as a PetaLinux app recipe, or by hand with the SDK cross compiler.

## 6. RCDAQ plugin

A new device class next to `daq_device_h2gcroc3`. Name TBD, e.g. `daq_device_zybostream`.
Device arguments: event type, subevent ID, IP, port, trigger flag.

- `init()`: connect (with a timeout); on failure return an error, so begin-run fails.
  Then send START(run number), read and discard frames until the ACK (2 s timeout),
  check the ACK's run number, and print board ID, firmware version and role.
- Trigger handler: as in `h2gcroc3TriggerHandler`, with `select()` and a 2 s timeout,
  but it must get the socket from the device on each call (a pointer or getter). The
  socket is new each run, so a copy made in the constructor would be stale.
- `put_data()`: read exactly one message:
  - the 16-byte header, then exactly `length` bytes, looping over partial `recv()`s
    (TCP has no message boundaries, unlike the UDP datagrams in the H2GCROC3 plugin);
  - `SO_RCVTIMEO` about 1 s, so a frame that stops halfway can't hang RCDAQ;
  - check magic, length against `max_length()`;
  - `recv()` = 0 → the board closed the connection → broken, with a message;
  - copy the payload (the firmware event) into the subevent unchanged, with a new
    hitformat number for the decoder.
- `endrun()`: send STOP, read and discard until END (timeout about 2 s), print the
  counts (triggers seen, sent, dropped), close the connection.
- C++: same standard as RCDAQ itself. As long as RCDAQ still has to build under C++17,
  avoid C++20-only features in the plugin.

Combining the boards: each board is its own subevent in the same RCDAQ event stream.
The two boards' events for the same trigger have equal timestamps after the offset
correction, so they can be matched offline. The offset is found per run from the data:
a histogram of the timestamp difference between neighbouring events of the two boards
shows a sharp peak (one or two neighbouring bins). Matching then uses that offset with a
window of ±1 to 2 clocks. Event numbers are not used for matching (they differ in
scenario 2). Doing this in the event builder is for later.

## 7. Test plan

1. **Software only, on a Linux PC:** the server with `SimSource` plus the RCDAQ plugin.
   Exercise the protocol and the error cases: kill the server in a run, start RCDAQ
   twice, give a wrong IP.
2. **The server on the Zybo Z7-20 PetaLinux, `SimSource`:** the network path, the
   service starting at boot.
3. **One board with firmware:** `AxisFifoSource`, internal pulser, check event numbers
   and the payload pattern, provoke drops by running fast with RCDAQ throttled.
4. **Clock over HDMI:** the consumer locks to the provider's clock. Check MMCM
   `locked`, and pull the cable to see what happens.
5. **Trigger scenario 1 (HDMI):** both boards in RCDAQ, the pulser on the provider.
   The offline timestamp difference must sit in one peak (expected 0 or ±1) for the
   whole run. Repeat after power cycles to see how the offset moves.
6. **Trigger scenario 3 (external pulse on both JE1):** the scope's pulse generator,
   equal cables. The offset now shows the HDMI latency L.
7. **Trigger scenario 2 (selective):** forward/local prescale and random drop; check
   that the offline matching finds exactly the triggers both boards saw.
8. **ZCU106:** new PL and `DmaSource` (the ZCU106 firmware). The server's protocol code
   and the RCDAQ plugin stay unchanged.

## 8. Open questions

- Does RCDAQ call `init()` in the order the devices were defined (needed for the SYNC order)?
- Second Z7-20 ordered (2026-12-13, "mostly the same hardware"): check its revision
  against the master XDC (HDMI, switch, Pmod pins) before loading our bitstream.
- Port number, maximum frame size, payload size for the demo.
- Should the BUSY go back over a second HDMI cable, or is "drop and count" enough for the demo?
- What the ZCU106 firmware will deliver (DMA type, driver), so that `DmaSource` can be
  planned early.
