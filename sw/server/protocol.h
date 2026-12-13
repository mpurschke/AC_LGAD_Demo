#pragma once

// TCP protocol between a board and RCDAQ (spec.md section 4).
// Every message starts with this 16-byte header; all fields little-endian,
// which is the native byte order of Zynq, ZynqMP and x86, so nobody converts.

#include <cstdint>

// The RCDAQ plugin includes this file too, and RCDAQ is still built as C++17,
// so the byte-order check has a C++17 fallback (std::endian is C++20).
#if __cplusplus >= 202002L
#include <bit>
static_assert(std::endian::native == std::endian::little, "the protocol assumes a little-endian host");
#else
static_assert(__BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__, "the protocol assumes a little-endian host");
#endif

namespace zdaq
{
constexpr uint32_t MAGIC       = 0x5A444151;     // "QADZ" in memory
constexpr uint16_t VERSION     = 2;     // 2: DATA = firmware event only
constexpr uint32_t MAX_PAYLOAD = 1 << 20;        // bytes
constexpr int      DEFAULT_PORT = 5555;

struct Header
{
    uint32_t magic;
    uint16_t version;
    uint16_t type;
    uint32_t length;     // payload bytes after the header, a multiple of 4
    uint32_t seq;        // per-direction message counter, from 0 per connection
};
static_assert(sizeof(Header) == 16);

// RCDAQ -> board
constexpr uint16_t START = 0x0001;   // u32 run number, u32 flags (0)
constexpr uint16_t STOP  = 0x0002;   // no payload

// board -> RCDAQ
constexpr uint16_t ACK   = 0x8001;   // u32 run, u32 board id, u32 firmware version, u32 status
constexpr uint16_t ERROR = 0x8002;   // u32 code, text padded with NULs to a multiple of 4
constexpr uint16_t END   = 0x8003;   // u32 run, u32 reserved, u64 triggers, u64 sent, u64 dropped
constexpr uint16_t DATA  = 0x8010;   // the firmware event, unchanged

// ACK status bits
constexpr uint32_t ST_MASTER = 1u << 0;   // this board is the clock master
constexpr uint32_t ST_LOCKED = 1u << 1;   // MMCM locked

// ERROR codes
constexpr uint32_t E_PROTOCOL = 1;   // bad header, unknown type, bad length
constexpr uint32_t E_STATE    = 2;   // START while running, STOP while not running
constexpr uint32_t E_SOURCE   = 3;   // the data source failed

// Firmware event (8 words): length in bytes of the whole event (32), board id,
// timestamp low, high, packet counter (= trigger number), and three fixed tags.
// Firmware versions before 0x5A440004 had no board id word and are refused.
constexpr uint32_t EVENT_WORDS = 8;
constexpr uint32_t MIN_FIRMWARE = 0x5A440004;
constexpr uint32_t TAG0 = 0xFEEDC0DE;
constexpr uint32_t TAG1 = 0xDECAFBAD;
constexpr uint32_t TAG2 = 0xF0F0F0F0;
constexpr double   CLOCK_HZ = 125.0e6;   // timestamp ticks per second
} // namespace zdaq
