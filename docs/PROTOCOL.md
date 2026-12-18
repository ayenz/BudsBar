# Huawei FreeBuds SPP control protocol ("MBB")

Target device: **HUAWEI FreeBuds SE 4 ANC** (factory Bluetooth name `HUAWEI FreeBuds SE 4 ANC`).
Users can rename their earbuds in Bluetooth settings, so do not rely on the factory name alone:
BudsBar matches Huawei / Honor names, and falls back to any paired headphone that offers an SPP
record (see `Sources/BudsBar/Device/DeviceMatching.swift`); the chosen address is then remembered.

Sources (studied December 2026, read-only):

- OpenFreebuds (`melianmiko/OpenFreebuds`, Python): `openfreebuds/driver/huawei/package.py`,
  `utils.py`, `driver/generic.py`, `handler/*`, `driver/per_model/buds_se_4.py`, unit tests with
  real traffic dumps in `driver/huawei/test/`, macOS transport in `openfreebuds_backend/darwin/`.
  It has a dedicated **FreeBuds SE 4 ANC** profile (commit `5fb94266`, 2026-05-03, "Initial
  FreeBuds SE 4 ANC impl (#89)"), built from a user-supplied traffic dump.
- FreeBuddy (`TheLastGimbus/FreeBuddy`, Dart): `lib/headphones/huawei/mbb.dart`,
  `freebuds4i/freebuds4i_impl.dart`, `huawei/PROTOCOL.md`, `test/unit/headphones_impl/`.
- GitHub issues: OpenFreebuds #89 (SE 4 ANC), #54 (SE 2), #99 (SE 3 request), #17 (SE).

A runnable reference implementation with self-tests is in [`protocol_ref.py`](protocol_ref.py)
(`python3 -I docs/protocol_ref.py`).

---

## 1. Transport

| Item | Value |
|---|---|
| Link | Bluetooth Classic (BR/EDR), already paired + connected (A2DP/HFP). |
| Protocol | RFCOMM stream socket (Serial Port Profile style). |
| SDP lookup | Find the service whose ServiceClassIDList contains **SPP `0x1101`** (`00001101-0000-1000-8000-00805F9B34FB`) and read its RFCOMM channel from the ProtocolDescriptorList. |
| Typical channel | **1 for FreeBuds SE 4 ANC** (also SE 2). Most other Huawei models use **16** (4i, 5i, Pro, ...). OpenFreebuds author: "they keep changing the port, model to model, 16 or 1". |
| Fallback order (OpenFreebuds macOS transport, validated on Pro 4) | 1) service with SPP UUID 0x1101; 2) any RFCOMM service whose channel equals the per-model default (1 for SE 4); 3) service whose name contains "serial"; 4) hard-coded default channel. |
| Auth/handshake | None. No pairing key exchange, no hello packet. Commands are accepted right after the RFCOMM channel opens (see section 5). |

### macOS notes (IOBluetooth)

OpenFreebuds' Darwin transport (`openfreebuds_backend/darwin/rfcomm_transport.py`) does:

1. `IOBluetoothDevice(addressString: "XX-XX-XX-XX-XX-XX")`; if `!isConnected()` → `openConnection()`.
2. `performSDPQuery(nil)` (refresh records), then walk `device.services` →
   attribute `0x0001` (ServiceClassIDList) and `0x0004` (ProtocolDescriptorList; entry with UUID
   `0x0003` RFCOMM, second element = channel). In Swift you can use
   `IOBluetoothSDPServiceRecord.getRFCOMMChannelID(_:)` directly (the attribute walking exists only
   because PyObjC bridges that call badly).
3. `openRFCOMMChannelSync(&channel, withChannelID: ch, delegate: self)`; wait for
   `rfcommChannelOpenComplete(_:status:)` (they time out after 10 s).
4. Receive via `rfcommChannelData(_:data:length:)`, send via `writeAsync`/`writeSync`.
   Delegate callbacks arrive on the run loop of the thread that opened the channel (use the main
   run loop).
5. App needs `NSBluetoothAlwaysUsageDescription` in Info.plist (and the
   `com.apple.security.device.bluetooth` entitlement if sandboxed).

Only one RFCOMM client per channel is usually possible: if Huawei AI Life on a phone is connected
to the buds at the same time, opening may fail or the phone app may be kicked.

---

## 2. Packet framing

All multi-byte integers are **big-endian**.

```
offset  size  field
0       1     magic       = 0x5A ('Z')
1       2     length      = u16 BE, = 1 + 2 + len(TLV bytes)
                             (counts the 0x00 byte, service id, command id and all TLVs;
                              excludes magic, the length field itself and the CRC)
3       1     0x00        (always zero; parsers reject frames where this is not 0)
4       1     service id
5       1     command id
6       n     TLV parameters (zero or more)
6+n     2     CRC16, big-endian
```

Total frame size = `length + 5`.

FreeBuddy treats byte 1 as part of the magic (`5A 00`) and byte 2 as a one-byte length; that is
equivalent for frames shorter than 256 bytes. Implement the u16 form (OpenFreebuds).

### TLV parameters

```
type (1 byte) | len (1 byte) | value (len bytes)
```

- Types are small integers (1, 2, 3, ...), plus `0x7F` (127) used for the generic status code.
- **Read requests** list the wanted types with **len = 0** (empty value), e.g. `01 00 02 00`.
  An empty param list also usually works, but the official app sends the zero-length list.
- Integer values are 1 byte; action codes are **signed** (`-1` = `0xFF` = "off/none").
- Order is preserved; duplicate types are not used.
- **Long lengths:** both reference projects only ever use a single length byte (0..255) and never
  observed longer values on earbuds. Treat len as `u8`. (Huawei's watch protocol uses a 7-bit
  varint for TLV lengths; if you ever see a len byte >= 0x80 in a frame whose size would otherwise
  not add up, that is the likely explanation. Not expected for the SE 4 command set.)

### CRC

**CRC-16/XMODEM**: polynomial `0x1021`, init `0x0000`, no input/output reflection, xorout `0x0000`
(check value for ASCII `"123456789"` = `0x31C3`). Computed over **every byte from the 0x5A magic up
to and including the last TLV byte** (i.e. the whole frame except the 2 CRC bytes). Appended
big-endian (high byte first).

```swift
func crc16Xmodem(_ data: some Sequence<UInt8>) -> UInt16 {
    var crc: UInt16 = 0
    for b in data {
        crc ^= UInt16(b) << 8
        for _ in 0..<8 { crc = (crc & 0x8000) != 0 ? (crc << 1) ^ 0x1021 : crc << 1 }
    }
    return crc
}
```

Verified: the Python implementation in `protocol_ref.py` reproduces the CRC of all 31 real-device
frames found in the OpenFreebuds and FreeBuddy test suites (battery, low latency, auto-pause, swipe,
double tap, long tap, ANC set, generic ACK).

### Receiving

RFCOMM is a byte stream: one read may contain a partial frame or several frames back to back.
Buffer, find `0x5A`, require byte 3 == `0x00`, read `length`, wait for `length + 5` bytes, verify CRC,
consume. On a bad header/CRC drop one byte and resync. (`StreamDecoder` in `protocol_ref.py`.)

### Worked examples (CRC computed and cross-checked)

**A. Battery read request** – service `0x01`, command `0x08`, ask for params 1, 2, 3 (captured from a
real device; reproduced by the encoder):

```
5A | 00 09 | 00 | 01 08 | 01 00  02 00  03 00 | FB B9
```
length = 1 (00) + 2 (01 08) + 6 (TLVs) = 9 → `00 09`; CRC over `5A 00 09 00 01 08 01 00 02 00 03 00`
= `0xFBB9`.

**B. Battery response / push** (real frame from FreeBuddy docs, command `01 27`):

```
5A 00 10 00 01 27 | 01 01 5A | 02 03 5A 64 0F | 03 03 00 00 01 | BE D9
```
param1 = 0x5A = 90 % (lowest bud), param2 = L 90 %, R 100 %, case 15 %, param3 = L not charging,
R not charging, case charging.

**C. Set ANC = noise cancellation** – service `0x2B`, command `0x04`, param 1 = `[mode=01, FF]`
(byte-identical to FreeBuddy's unit test):

```
5A | 00 07 | 00 | 2B 04 | 01 02 01 FF | FF EC
```

More encoder output:

| Request | Bytes |
|---|---|
| ANC read | `5a 00 07 00 2b 2a 01 00 02 00 1d 33` |
| ANC off | `5a 00 07 00 2b 04 01 02 00 00 d2 2d` |
| ANC awareness | `5a 00 07 00 2b 04 01 02 02 ff aa bf` |
| ANC level = dynamic (while ANC on) | `5a 00 07 00 2b 04 01 02 01 03 d1 7f` |
| Double-tap read (real) | `5a 00 07 00 01 20 01 00 02 00 e8 97` |
| Triple-tap read | `5a 00 07 00 01 26 01 00 02 00 25 12` |
| Long-tap read (real) | `5a 00 07 00 2b 17 01 00 02 00 30 a7` |
| EQ read | `5a 00 13 00 2b 4a 01 00 02 00 03 00 04 00 05 00 06 00 07 00 08 00 e9 0c` |
| EQ set preset 2 | `5a 00 06 00 2b 49 01 01 02 1f 79` |
| Low latency read (real) | `5a 00 05 00 2b 6c 02 00 b8 20` |
| Low latency on (real) | `5a 00 06 00 2b 6c 01 01 01 a4 11` |
| Device info read (params 0..31) | `5a 00 43 00 01 07 00 00 01 00 … 1f 00 8b e9` |

---

## 3. Command table

Notation: `SSCC` = service id + command id in hex. "Read" = request with zero-length params
listed; the response comes back with the **same** `SSCC` and filled params. Writes use a different
`SSCC` (usually read id − 1) and are answered on the write id.

### Write responses (generic)

A write is acknowledged on the same `SSCC` with either:
- `7F 04 00 01 86 A0` – param 127 = u32 `100000` = **success** (seen for 2b10, 2b6c), or
- an echo-style small param, e.g. `03 01 00`, `02 01 01`, `06 01 00` (seen for 011f, 2b1e, 2b16,
  2b18, 2ba2). Treat any reply as "done" and **re-read** the setting to confirm (both reference
  apps do this). Other values in param 127 are probably error codes (not documented).

Some newer models do not ACK some writes at all – use a timeout (OpenFreebuds: 5 s) and do not block.

### 3.1 Device info – `0107`

- Request: read params `0..31` (OpenFreebuds asks for all of them; device returns those it has).
- Response params (strings, UTF-8; fall back to GBK):

| Type | Meaning |
|---|---|
| 3 | hardware version |
| 7 | software / firmware version |
| 9 | serial number |
| 10 | device sub-model |
| 15 | device model (e.g. product code) |
| 24 | per-earbud serials, format `L-<sn>,R-<sn>` |
| other | unknown, keep as raw/hex |

### 3.2 Battery – read `0108`, push `0127`

- Request: read params 1, 2, 3.
- Response / unsolicited push (same layout on `0108` and `0127`):

| Type | Len | Meaning |
|---|---|---|
| 1 | 1 | "global" level % (= lowest connected bud) |
| 2 | 3 | left %, right %, case % (`0` = unknown / not reported, e.g. bud in closed case) |
| 3 | 3 | charging flags left, right, case (`1` = charging). Unreliable for buds; case state only updates while a bud is inside. |

- Older devices send only params 1 and 3 (len 1). Sometimes `0108` returns params with len 0 –
  ignore those (check lengths).
- `0127` is pushed whenever the device decides (level change); not on connect – query `0108` at start.

### 3.3 ANC – read `2B2A`, write `2B04`, notifications `2B2A` / `2B03`

Read request: params 1, 2. Response param 1 is **2 bytes: `[level, mode]`** (note the order):

| mode (byte 1) | meaning |
|---|---|
| 0 | off ("normal") |
| 1 | noise cancellation |
| 2 | awareness (transparency) |

| level (byte 0), when mode = 1 | meaning (5i / SE 4 profile) |
|---|---|
| 0 | normal / general |
| 1 | comfort (light) |
| 2 | ultra (deep) |
| 3 | dynamic (adaptive) |

On 4i (no levels) the device reports `[4, 1]` for ANC on, `[0, 0]` off, `[0, 2]` awareness – so treat
unknown level values as "default". When mode = 2, some models (Pro series, `w_voice_boost`) use
level 1 = voice boost, 2 = normal; not enabled for SE 4.

Write `2B04`, param 1 = **2 bytes `[mode, x]`** (note: order differs from the read):

| Action | param 1 |
|---|---|
| off | `00 00` |
| cancellation | `01 FF` |
| awareness | `02 FF` |
| change level while ANC on | `01 <level>` (e.g. `01 03` = dynamic) |

`FF` means "keep current/default level". (OpenFreebuds always sends `FF`, even for off, due to a
bytes-vs-int comparison; FreeBuddy sends `00 00` for off. `00 00` is the safer choice.)

After a write the device echoes the new state on `2B2A`. Also the device **pushes `2B2A`
unsolicited** when the user switches mode via the long-press gesture. Some older models instead
push `2B03` with param 1 = 0..2; the right reaction is to re-read `2B2A`. OpenFreebuds ignores
the `2B04` ack.

### 3.4 Gestures

Common action code enum (signed byte):

| code | action |
|---|---|
| -1 (`FF`) | off / nothing |
| 0 | voice assistant (for long tap: assistant) |
| 1 | play / pause |
| 2 | next track |
| 7 | previous track |
| 10 (`0A`) | switch / cycle ANC (long tap) |
| 18 (`12`) | volume up (long tap, SE 4 extra option) |
| 19 (`13`) | volume down (long tap, SE 4 extra option) |

The read response also includes a **list of codes the device supports** (param 3) – use it to build
the UI instead of hard-coding. In-call actions: `-1` off, `0` answer/hang up.

#### Double tap – read `0120`, write `011F`

Read params 1, 2. Response:

| Type | Meaning |
|---|---|
| 1 | left action (1 byte, signed) |
| 2 | right action |
| 3 | supported action codes (list of signed bytes) |
| 4 | in-call action (`-1` off, `0` answer) |
| 6 | supported in-call codes |

Real example response: `01 01 01 | 02 01 02 | 03 05 01 07 02 00 FF | 04 01 FF | 06 02 00 FF`
→ L=play/pause, R=next, supported {1,7,2,0,-1}, in-call off, in-call options {0,-1}.

Write: one param per change: `01 01 <code>` (left), `02 01 <code>` (right), `04 01 <code>` (in-call).
Example: left = next → `5a 00 06 00 01 1f 01 01 02 03 c1`.

#### Triple tap – read `0126`, write `0125`

Same layout and codes as double tap (params 1, 2, 3; usually no in-call).

#### Long tap ("touch and hold") – split store

Two settings: what the hold does (`2B17`/`2B16`), and which ANC modes it cycles through
(`2B19`/`2B18`).

- Read `2B17` (params 1, 2): 1 = left action, 2 = right action, 3 = supported codes,
  4 = in-call action, 6 = supported in-call codes.
  Real example: `01 01 0A | 02 01 0A | 03 0D 00 01 02 … 0A 0E 0F | 04 01 00 | 06 02 00 FF`.
- Write `2B16`: `01 01 <code>` left, `02 01 <code>` right, `04 01 <code>` in-call.
  Example: left = off → `5a 00 06 00 2b 16 01 01 ff 80 1e`.
- Read `2B19` (params 1, 2): 1 = left cycle, 2 = right cycle, 3 = supported cycle codes.
- Write `2B18`: `01 01 <cycle>` / `02 01 <cycle>`.

| cycle code | modes cycled |
|---|---|
| 1 | off ↔ ANC |
| 2 | off → ANC → awareness (all three) |
| 3 | ANC ↔ awareness |
| 4 | off ↔ awareness |

(Older non-split models use `2B17`/`2B16` with codes −1, 3, 5, 6, 9 for the same thing – not SE 4.)

#### Swipe – read `2B1F`, write `2B1E` (not on SE 4)

Params 1/2: `0` = volume, `-1` off. Write both params.

### 3.5 Low latency – `2B6C` (read and write use the same id)

- Read: param 2 (empty) → response param 2 = `00` off / `01` on.
- Write: param 1 = `01` on / `00` off → ack `7F 04 000186A0`. Re-read after ~1 s.

### 3.6 Equalizer – read `2B4A`, write `2B49`

- Read params 1..8. Response: 2 = current preset id (1 byte), 3 = list of available preset ids,
  8 = custom presets (36-byte records: id, n_bands, n band gains (signed), UTF-8 name NUL-padded).
- Set built-in preset: `2B49` param 1 = `[id]`.
- SE 4 / SE 2 / 5i built-in presets: **1 = default, 2 = bass boost, 3 = treble boost, 9 = voices**.
- Custom presets (not on SE 4): `2B49` params 1 id, 2 band count, 3 gains, 4 name, 5 action
  (1 = save, 2 = delete).

### 3.7 Wear detection / auto-pause – read `2B11`, write `2B10` (probably not on SE 4)

Read param 1 → `00`/`01`. Write param 1 = `00`/`01` → ack `7F 04 000186A0`.

### 3.8 Other commands seen (other models)

| Feature | Read | Write | Notes |
|---|---|---|---|
| In-ear events | – | – | push `2B03` params 8 (left) / 9 (right) = 0/1; newer push `2B25` params 1, 2 = 0/1 |
| Sound quality preference | `2BA3` (resp param 2) | `2BA2` param 1 | 0 = connectivity, 1 = quality (5i) |
| Dual connect | `2B2F` / enum `2B31` | `2B2E`, preferred `2B32`, exec `2B33` | change event `2B36` |
| Voice language | `0C02` | `0C01` | |
| Pinch / power button | `2B93` | `2B92` | Pro / FreeClip only |
| Device log spam | – | – | push `0A0D` containing JSON debug lines – **ignore** |

### 3.9 Unsolicited notifications summary

| SSCC | When | Handling |
|---|---|---|
| `0127` | battery level / charging change | parse like `0108` |
| `2B2A` | ANC mode changed (gesture, or echo after `2B04`) | parse like ANC read |
| `2B03` | in-ear change (params 8/9) or legacy ANC change (param 1 = 0..2) | update in-ear; if param 1 present, re-read `2B2A` |
| `2B25` | per-bud in-ear state | params 1, 2 |
| `0A0D` | firmware debug log (JSON text) | drop |

---

## 4. What applies to FreeBuds SE 4 ANC

OpenFreebuds' SE 4 ANC profile (`buds_se_4.py`, from a real traffic dump, issue #89; a user
confirmed info/battery, EQ, double tap w/ in-call, triple tap and low latency work on the closely
related SE 2 profile, long tap fixed afterwards):

| Feature | Commands | Confidence |
|---|---|---|
| RFCOMM channel 1 (SPP 0x1101 via SDP) | – | **High** (explicit in profile; author notes SE 2 also uses 1) |
| Device info | `0107` | **High** |
| Battery L/R/case + charging | `0108`, push `0127` | **High** |
| ANC mode off / on / awareness | `2B2A` / `2B04` | **High** (in profile; it is the "ANC" variant) |
| ANC levels incl. dynamic | `2B04` `01 <lvl>` | **Medium** (profile enables `w_cancel_lvl` + `w_cancel_dynamic`, copied from 5i; budget model may only expose a subset – validate) |
| Double tap L/R + in-call | `0120` / `011F` | **High** |
| Triple tap L/R | `0126` / `0125` | **High** |
| Long tap L/R action (off, ANC switch, assistant, vol up/down) | `2B17` / `2B16` | **High** (`w_right=True, w_extra_options=True`) |
| Long tap ANC cycle modes | `2B19` / `2B18` | **Medium** |
| EQ presets 1/2/3/9 | `2B4A` / `2B49` | **High** |
| Low latency | `2B6C` | **High** |
| In-ear / auto-pause | `2B03`, `2B11` / `2B10` | **Low** (not in profile; SE-series buds likely have no wear sensor) |
| Swipe, dual connect, sound quality, language | various | **Low** (not in profile) |

### Safe read-only probe order

All of these only read; send one, wait for the reply (timeout 3 s), then the next:

1. `0107` device info – `5a 00 43 00 01 07 00 00 01 00 … 1f 00 8b e9` (or a short form with params 3, 7, 9, 15)
2. `0108` battery – `5a 00 09 00 01 08 01 00 02 00 03 00 fb b9`
3. `2B2A` ANC state – `5a 00 07 00 2b 2a 01 00 02 00 1d 33`
4. `0120` double tap – `5a 00 07 00 01 20 01 00 02 00 e8 97`
5. `0126` triple tap – `5a 00 07 00 01 26 01 00 02 00 25 12`
6. `2B17` long tap – `5a 00 07 00 2b 17 01 00 02 00 30 a7`
7. `2B19` long-tap ANC cycle – `5a 00 07 00 2b 19 01 00 02 00 ff 0f`
8. `2B4A` EQ – `5a 00 13 00 2b 4a 01 00 02 00 03 00 04 00 05 00 06 00 07 00 08 00 e9 0c`
9. `2B6C` low latency – `5a 00 05 00 2b 6c 02 00 b8 20`
10. Optional, to see whether they exist: `2B11` auto-pause (`5a 00 05 00 2b 11 01 00 77 2a`),
    `2BA3` sound quality, `2B2F` dual connect. No reply within the timeout = unsupported.

First safe write to test: ANC mode (`2B04`) – easy to observe and revert; then confirm via the
`2B2A` echo.

---

## 5. Handshake / init

- **None required.** Neither OpenFreebuds nor FreeBuddy sends any hello, auth or session setup.
  After the RFCOMM channel is open they immediately send read requests (OpenFreebuds: one handler
  after another, each waiting for its response; 3 s timeout, up to 5 retries).
- Recommended client behaviour:
  - Serialize requests per response id (OpenFreebuds keeps one pending request per `SSCC`; replies
    are matched by `SSCC`, there is no sequence number).
  - Any frame whose `SSCC` is not awaited is an unsolicited notification – dispatch by `SSCC`.
  - Re-query missing state periodically (FreeBuddy re-sends reads every 3 s until it has battery,
    ANC and settings) – the device sometimes drops the first requests right after connect.
  - Drop frames that fail CRC or magic checks; frames with length < 4 carry no command (OpenFreebuds
    skips them).

## 6. Uncertainties

- ANC level support on SE 4 (the profile was copied from 5i; levels/dynamic may not exist on the
  budget model).
- Whether SE 4 exposes wear detection, swipe or dual connect commands (not in the profile).
- Meaning of the second ANC write byte beyond `FF` = default / level value.
- Error codes in param `0x7F` other than `100000` (success).
- TLV values ≥ 128/256 bytes (varint length) – not observed on earbuds.

## 7. Verified on a real FreeBuds SE 4 ANC (firmware 1.9.0.199, December 2026)

- RFCOMM channel 1 via SPP SDP record. Right after opening, the buds push `0106` (no params) and
  `0127` (battery).
- `0108` / `0127` replies carry extra params 4 (`14 0A`), 5 (`00 00`), 6 (`0A`) – meaning unknown,
  ignored.
- `2B2A` reports `[level, mode]`; ANC levels 0..3 all work (dynamic = 3). After a `2B04` write the
  buds ACK with `2B04` param 2 = `00`, push `2B2A`, and push an unknown `2BB4` (`01 01 1D 02 01 00`).
- `0120` double tap: supported list `00 01 02 07` (no "off"); param 4 = in-call (0 = answer,
  -1 = off), param 5 mirrors it; no param 6. Write ACK: param 3 = slot written.
- `0126` triple tap: supported `02 07 FF`, no in-call.
- `2B17` long tap: supported `00 0A 12 13 FF`, in-call supported `00 FF` (param 6).
- `2B19` / `2B18` ANC cycle is **one shared setting**: writing param 1 sets both left and right;
  a param 2 write gets no ACK and changes nothing. Supported list is reported as `01..0A`; only
  1–4 have a known meaning.
- `2B4A` EQ: built-ins `01 02 03 09`; params 4 (`01`), 5 (band count `0A`), 6 (current gains),
  7 (current name, 24 bytes NUL-padded), 8 (user presets, 36-byte records). User presets have ids
  ≥ 100. Selecting a built-in: `2B49 01 01 <id>`; selecting a user preset needs the full record
  (params 1 id, 2 band count, 3 gains, 4 name, 5 = 1). Both ACK with `7F 04 000186A0`.
- `2B6C` low latency: write ACK `7F 04 000186A0`, read back after ~1 s.
