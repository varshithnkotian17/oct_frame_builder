# OCT Modem Frame Builder

**Assignment:** SpaceRelays — DSP Engineer  
**Standard Reference:** SDA OCT Standard v4.0.0  
**Author:** Varshith Kotian  
**Date:** February 2026

---

## Overview

Synchronous Verilog module that constructs OCT modem frames from payload data. The module accepts payload bytes via a streaming interface and outputs a correctly structured frame word-by-word, suitable for downstream transmission.

## Architecture

### Frame Format

The output frame is byte-oriented (8-bit words) with the following structure:

```
+------------+----------+---------+-----------+
| Preamble   | Header   | Payload | CRC-16    |
| (4 bytes)  | (4 bytes)| (N bytes)| (2 bytes) |
+------------+----------+---------+-----------+
```

**Preamble** — 4 × `0xAA`. Alternating-bit pattern used by the receiver for clock/symbol synchronization.

**Header** — 4 bytes:

| Byte | Field              | Description                     |
|------|--------------------|---------------------------------|
| 0    | Frame Type         | Identifies frame class (`0x01`) |
| 1    | Payload Length MSB  | Upper 8 bits of payload length  |
| 2    | Payload Length LSB  | Lower 8 bits of payload length  |
| 3    | Reserved           | `0x00`                          |

**Payload** — 1 to 255 bytes of user data, streamed in via `payload_data` / `payload_valid`.

**CRC-16** — CRC-16-CCITT computed over Header + Payload bytes (polynomial `0x1021`, initial value `0xFFFF`, MSB-first output).

### FSM

The module is controlled by a 6-state finite state machine:

```
               start_frame
    IDLE ──────────────────► PREAMBLE
     ▲                          │
     │                    (4 words done)
     │                          ▼
   DONE ◄──── CRC ◄──── PAYLOAD ◄──── HEADER
     │         (2 words)  (N words)   (4 words)
     │
     └──► PREAMBLE   (back-to-back, if start_frame asserted in DONE)
```

| State      | Action                                                   |
|------------|----------------------------------------------------------|
| `IDLE`     | Wait for `start_frame`. Latch `payload_length`.         |
| `PREAMBLE` | Output `PREAMBLE_BYTE` for `PREAMBLE_LEN` cycles.       |
| `HEADER`   | Output header bytes; begin CRC accumulation.             |
| `PAYLOAD`  | Forward `payload_data` when `payload_valid`; update CRC. |
| `CRC`      | Output CRC-16 (MSB then LSB).                            |
| `DONE`     | Pulse `frame_done`. Support back-to-back via `start_frame`. |

### Control / Datapath Separation

- **Control path:** FSM state register, next-state logic, word/payload counters.
- **Data path:** CRC accumulator, header byte mux, output register.

### Interface

| Port             | Dir | Width | Description                               |
|------------------|-----|-------|-------------------------------------------|
| `clk`            | In  | 1     | System clock (rising-edge active)         |
| `rst_n`          | In  | 1     | Active-low synchronous reset              |
| `start_frame`    | In  | 1     | Begin new frame construction              |
| `payload_length` | In  | 16    | Number of payload words in this frame     |
| `payload_valid`  | In  | 1     | Payload word valid strobe                 |
| `payload_data`   | In  | 8     | Payload word input                        |
| `frame_valid`    | Out | 1     | Frame word valid strobe                   |
| `frame_data`     | Out | 8     | Frame word output                         |
| `frame_done`     | Out | 1     | Pulses on last word of frame              |
| `busy`           | Out | 1     | High while frame construction is active   |

### Parameters

| Parameter       | Default  | Description                  |
|-----------------|----------|------------------------------|
| `DATA_WIDTH`    | 8        | Word width (bits)            |
| `PREAMBLE_LEN`  | 4        | Number of preamble words     |
| `PREAMBLE_BYTE` | `0xAA`   | Preamble pattern             |
| `HEADER_LEN`    | 4        | Number of header words       |
| `FRAME_TYPE`    | `0x01`   | Frame type field value       |
| `CRC_WIDTH`     | 16       | CRC register width           |
| `CRC_LEN`       | 2        | CRC output words             |
| `CRC_POLY`      | `0x1021` | CRC-16-CCITT polynomial      |
| `CRC_INIT`      | `0xFFFF` | CRC initial seed             |
| `MAX_PAYLOAD`   | 255      | Maximum payload length       |
| `PL_CNT_WIDTH`  | 16       | Payload counter width (bits) |

## Assumptions

Since the full SDA OCT Standard v4.0.0 specification is not publicly available, the following assumptions have been made:

1. **Word width:** 8-bit (byte-oriented), consistent with typical modem framing.
2. **Preamble:** 4 bytes of `0xAA` (alternating bits) for receiver synchronization. Exact pattern and length configurable via parameters.
3. **Header format:** 4-byte header containing frame type, 16-bit payload length, and a reserved byte. This structure provides sufficient metadata for the receiver to parse the frame.
4. **CRC algorithm:** CRC-16-CCITT (polynomial `0x1021`, seed `0xFFFF`), widely used in space communication protocols. CRC is computed over header and payload only (not preamble).
5. **Optional parity:** Not implemented. The CRC-16 provides sufficient error detection for this design scope. This is the most common configuration in practice.
6. **Payload length:** Assumed to be provided as a 16-bit value alongside `start_frame`. Maximum payload is 255 bytes by default (parameter-configurable).
7. **Reset:** Interpreted as synchronous active-low reset per the interface specification.
8. **Back-to-back operation:** Supported by asserting `start_frame` during the `DONE` state; the module transitions directly to `PREAMBLE` with no idle gap.

## Simulation

### Prerequisites

- [Icarus Verilog](http://iverilog.icarus.com/) (`iverilog`, `vvp`)
- [GTKWave](http://gtkwave.sourceforge.net/) (optional, for waveform viewing)

### Run

```bash
make sim       # Compile and run testbench
make wave      # Open waveform in GTKWave
make clean     # Remove generated files
```

### Expected Output

```
TEST 1: Single Frame (4-byte payload)        → PASS
TEST 2: Back-to-Back Frames                  → PASS
TEST 3: Stalled Payload (valid gaps)         → PASS
TEST 4: Reset During Active Frame            → PASS
```

The testbench is self-checking: it captures output frames and verifies preamble, header, payload, and CRC against a reference model.

## File Structure

```
.
├── Makefile
├── README.md
├── rtl/
│   └── oct_frame_builder.v      # Synthesizable RTL
└── tb/
    └── oct_frame_builder_tb.v   # Self-checking testbench
```

## License

This work was created as part of a hiring assignment for SpaceRelays.
