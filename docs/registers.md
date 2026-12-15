# Messages, registers and commands

Quick reference for firmware version 0x5A440004 and protocol version 2. The full design is in
[spec.md](../spec.md).

## TCP messages

Every message starts with a 16-byte header, all fields little-endian:

| Offset | Type | Field |
|-------:|------|-------|
| 0 | u32 | magic 0x5A444151 |
| 4 | u16 | protocol version, 2 |
| 6 | u16 | message type (below) |
| 8 | u32 | payload length in bytes, a multiple of 4 |
| 12 | u32 | sequence number, per direction, from 0 per connection |

| Type | Name | Direction | Payload |
|------|------|-----------|---------|
| 0x0001 | START | RCDAQ → board | u32 run number, u32 flags (0) |
| 0x0002 | STOP | RCDAQ → board | none |
| 0x8001 | ACK | board → RCDAQ | u32 run, u32 board id, u32 firmware version, u32 status (bit0 clock master, bit1 MMCM locked) |
| 0x8002 | ERROR | board → RCDAQ | u32 code (1 protocol, 2 state, 3 data source), text padded with NULs |
| 0x8003 | END | board → RCDAQ | u32 run, u32 reserved, u64 triggers, u64 events sent, u64 dropped |
| 0x8010 | DATA | board → RCDAQ | the firmware event (below), unchanged |

**Mode of operation:** RCDAQ does not configure the board. Its plugin only starts the
data flow in `init()` (START) and ends it in `endrun()` (STOP), the same way the H2GCROC3
plugin sends its start and stop sequences. The board is set up beforehand, outside RCDAQ
(trigger sources, pulser rate, train period: `zdaq_dump` on the board), and RCDAQ takes what
it finds. START enables the firmware and zeroes timestamp and counters; the settings stay
as they are.

Types 0x0003-0x00FF and 0x8004-0x80FF are free, e.g. for a STATUS query.

## Firmware event

8 words of 32 bit, all written by the firmware; the board software adds nothing:

| Word | Contents |
|-----:|----------|
| 0 | length of the whole event in bytes (32) |
| 1 | board id (SW1..0) |
| 2 | timestamp bits 31..0 (125 MHz ticks since clear) |
| 3 | timestamp bits 63..32 |
| 4 | packet counter = trigger number (a dropped trigger leaves a gap) |
| 5 | 0xFEEDC0DE |
| 6 | 0xDECAFBAD |
| 7 | 0xF0F0F0F0 |

No run number: RCDAQ keeps it. Firmware before 0x5A440004 had 7 words (no board id; the
server added run number and board id) and is refused by `zdaq_server`.

## RCDAQ packet

The plugin (`device_aclgad`) puts the payload of each DATA message unchanged into one
packet, hit format 320 (provisional); the message header is not stored. So the packet data
(after the RCDAQ packet header, i.e. what `ddump -g -s` prints) is the firmware event:

| Word (`iValue`) | Byte | Contents |
|----:|----:|----------|
| 0 | 0 | length in bytes (32) |
| 1 | 4 | board id |
| 2 | 8 | timestamp bits 31..0 |
| 3 | 12 | timestamp bits 63..32 |
| 4 | 16 | packet counter |
| 5..7 | 20..28 | 0xFEEDC0DE, 0xDECAFBAD, 0xF0F0F0F0 |

The packet is 12 words: 4 words of packet header and these 8 words, no padding.
Timestamp in user code (`iValue` returns int, so go through u32 to avoid sign extension):

```
uint64_t ts = (uint64_t(uint32_t(p->iValue(3))) << 32) | uint32_t(p->iValue(2));   // 8 ns ticks
```

## Firmware registers

Base address 0x43C0_0000. Times are in clocks of the shared 125 MHz clock (8 ns).

| Offset | Name | Access | Contents |
|-------:|------|--------|----------|
| 0x00 | VERSION | RO | 0x5A440005 |
| 0x04 | CONTROL | RW | bit0 enable; bit1 clear (write 1: zero timestamp, numbers, counters, and on the clock master send a SYNC over HDMI; reads 0) |
| 0x08 | STATUS | RO | bit0 clock master (SW3), bit1 MMCM locked, bits 5..4 board id (SW1..0), bit8 enabled, bit9 drops since clear, bit10 SYNC seen since clear (master: sent), bit11 HDMI TX hot plug (a receiver is connected) |
| 0x0C | INPUTS | RO | bits 3..0 switches, bits 11..8 buttons (raw) |
| 0x10 | TRAIN_PERIOD | RW | spacing of the BTN1 train (default 1,250,000 = 10 ms) |
| 0x14 | TRIG_SRC | RW | trigger sources: bit0 buttons, bit1 Pmod JE1, bit2 pulser, bit3 HDMI (consumer) (default 0xB) |
| 0x18 | TRIG_COUNT | RO | triggers while enabled |
| 0x1C | EVT_COUNT | RO | events written into the FIFO |
| 0x20 | DROP_COUNT | RO | triggers dropped because the FIFO was full |
| 0x24 | SOFT_TRIG | WO | any write: one trigger |
| 0x28 | PULSE_PERIOD | RW | spacing of the pulser (default 125,000 = 1 kHz) |
| 0x2C | FWD | RW | bit0 clock master: forward its triggers over HDMI d1 (default 1) |

All trigger sources work on every board; TRIG_SRC decides. A trigger on the clock master
(any source, soft trigger included) is forwarded to the consumer while FWD bit0 is set, and
the consumer takes it if TRIG_SRC bit3 is set.

HDMI (firmware 0x5A440005): clock master TX to consumer RX. The clock pair carries the
master's shared clock, d0 the SYNC and d1 the triggers, both as toggles (each change is one
SYNC or trigger). The consumer's MMCM runs from the cable; it is reset whenever SW3 changes
and every 10 ms while it is not locked, so a cable plugged in later is picked up.
The event FIFO (`axi_fifo_mm_s`) is at 0x43C1_0000.

## Board controls

| Control | Function |
|---------|----------|
| SW3 | on = clock master |
| SW1..0 | board id 0..3, IP address 192.168.80.100 + id |
| BTN0 | one trigger per press (debounced, so on a 1 ms grid) |
| BTN1 | trigger train while held |
| Pmod JE pin 1 | hardware trigger, 3.3 V LVCMOS, rising edge, 8 ns resolution, not debounced (pin 5 GND, pin 6 3.3 V) |
| LD0 / LD1 / LD2 / LD3 | trigger / enabled / drops since clear / heartbeat |
| LD6 | red = MMCM not locked, blue = clock master, green = consumer |

## Commands on the board

```
zdaq_dump -m 4 -f 50000 -q     # trigger source: pulser only, at 50 kHz
zdaq_dump -m 3 -q              # back to buttons + JE1
zdaq_dump -c -s 5              # enable + clear, 5 soft triggers, print the events
zdaq_dump -c -w 30             # enable + clear, print events for 30 s (press the buttons)
zdaq_dump -p 20                # BTN1 train every 20 ms
zdaq_server --source axis      # TCP server on port 5555 with the firmware events
                               #   (started at boot by /etc/init.d/zdaq-server)
zdaq_server --source sim --rate 1000   # same with simulated events
```

From a PC (`sw/server`, built with `make`):

```
zdaq_client 192.168.80.100 -t 20       # one run of 20 s, one line per event, checks everything
zdaq_client 192.168.80.100 -t 5 -q     # summary only
```
