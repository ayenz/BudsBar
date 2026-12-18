#!/usr/bin/env python3
"""
Reference encoder/decoder for the Huawei FreeBuds SPP ("MBB") control protocol.

No third-party dependencies. Run directly to execute the self-tests:

    python3 -I protocol_ref.py

Frame layout (all multi-byte integers big-endian):

    +------+-----------+------+---------+---------+--------------+--------+
    | 0x5A | LEN (u16) | 0x00 | SERVICE | COMMAND | TLV params.. | CRC16  |
    +------+-----------+------+---------+---------+--------------+--------+
      1 B      2 B       1 B     1 B       1 B        n B          2 B

    LEN   = 1 (the 0x00 byte) + 2 (service+command) + n (TLV bytes)
          = total_frame_length - 5
    CRC16 = CRC-16/XMODEM (poly 0x1021, init 0x0000, no reflection, no xorout)
            over every byte from 0x5A up to and including the last TLV byte.
    TLV   = type (1 B) | length (1 B) | value (length B)
"""

from __future__ import annotations

from dataclasses import dataclass, field

MAGIC = 0x5A


# --------------------------------------------------------------------------
# CRC
# --------------------------------------------------------------------------

def crc16_xmodem(data: bytes) -> int:
    """CRC-16/XMODEM: poly 0x1021, init 0x0000, refin/refout false, xorout 0."""
    crc = 0x0000
    for b in data:
        crc ^= b << 8
        for _ in range(8):
            if crc & 0x8000:
                crc = ((crc << 1) ^ 0x1021) & 0xFFFF
            else:
                crc = (crc << 1) & 0xFFFF
    return crc


# --------------------------------------------------------------------------
# Packet model
# --------------------------------------------------------------------------

@dataclass
class Packet:
    service: int
    command: int
    # Ordered list of (type, value). Order is preserved on the wire.
    params: list[tuple[int, bytes]] = field(default_factory=list)

    # ---- helpers -------------------------------------------------------
    @property
    def cmd_id(self) -> bytes:
        return bytes([self.service, self.command])

    def param(self, *types: int) -> bytes | None:
        """Return the value of the first matching param type, or None."""
        for t in types:
            for pt, pv in self.params:
                if pt == t:
                    return pv
        return None

    # ---- builders ------------------------------------------------------
    @staticmethod
    def read(service: int, command: int, types: list[int]) -> "Packet":
        """Read request: every requested param is sent with zero length."""
        return Packet(service, command, [(t, b"") for t in types])

    @staticmethod
    def write(service: int, command: int, params: list[tuple[int, bytes | int]]) -> "Packet":
        """Write request. int values are encoded as one signed byte (-1 -> 0xFF)."""
        out = []
        for t, v in params:
            if isinstance(v, int):
                v = v.to_bytes(1, "big", signed=v < 0)
            out.append((t, bytes(v)))
        return Packet(service, command, out)

    # ---- encode / decode ----------------------------------------------
    def to_bytes(self) -> bytes:
        body = bytes([self.service, self.command])
        for t, v in self.params:
            if len(v) > 0xFF:
                raise ValueError("TLV value longer than 255 bytes is not supported")
            body += bytes([t, len(v)]) + v
        length = 1 + len(body)  # the 0x00 byte + service/command + TLVs
        frame = bytes([MAGIC]) + length.to_bytes(2, "big") + b"\x00" + body
        return frame + crc16_xmodem(frame).to_bytes(2, "big")

    @staticmethod
    def from_bytes(frame: bytes, verify_crc: bool = True) -> "Packet":
        if len(frame) < 8:
            raise ValueError("frame too short")
        if frame[0] != MAGIC or frame[3] != 0x00:
            raise ValueError("bad magic")
        length = int.from_bytes(frame[1:3], "big")
        if len(frame) != length + 5:
            raise ValueError(f"length mismatch: header says {length}, frame has {len(frame) - 5}")
        if verify_crc:
            want = int.from_bytes(frame[-2:], "big")
            got = crc16_xmodem(frame[:-2])
            if want != got:
                raise ValueError(f"CRC mismatch: frame {want:04x}, computed {got:04x}")
        pkt = Packet(frame[4], frame[5])
        pos, end = 6, len(frame) - 2
        while pos < end:
            if pos + 2 > end:
                raise ValueError("truncated TLV header")
            t, ln = frame[pos], frame[pos + 1]
            if pos + 2 + ln > end:
                raise ValueError("truncated TLV value")
            pkt.params.append((t, frame[pos + 2:pos + 2 + ln]))
            pos += 2 + ln
        return pkt

    def __str__(self) -> str:
        ps = ", ".join(f"{t}={v.hex() or '<empty>'}" for t, v in self.params)
        return f"{self.service:02x}{self.command:02x} [{ps}]"


class StreamDecoder:
    """Reassembles frames from an RFCOMM byte stream (frames may be split or
    concatenated across reads). Resynchronises on 0x5A after garbage."""

    def __init__(self) -> None:
        self.buf = bytearray()

    def feed(self, data: bytes) -> list[Packet]:
        self.buf.extend(data)
        out: list[Packet] = []
        while True:
            # Drop bytes until the magic byte
            while self.buf and self.buf[0] != MAGIC:
                del self.buf[0]
            if len(self.buf) < 4:
                break
            length = int.from_bytes(self.buf[1:3], "big")
            total = length + 5
            if self.buf[3] != 0x00 or length < 3 or length > 4096:
                del self.buf[0]  # not a real header, resync
                continue
            if len(self.buf) < total:
                break
            frame = bytes(self.buf[:total])
            try:
                out.append(Packet.from_bytes(frame))
                del self.buf[:total]
            except ValueError:
                del self.buf[0]  # bad CRC: resync
        return out


# --------------------------------------------------------------------------
# High-level builders for the commands relevant to FreeBuds SE 4 ANC
# --------------------------------------------------------------------------

def req_device_info() -> Packet:
    return Packet.read(0x01, 0x07, list(range(32)))


def req_battery() -> Packet:
    return Packet.read(0x01, 0x08, [1, 2, 3])


def req_anc() -> Packet:
    return Packet.read(0x2B, 0x2A, [1, 2])


ANC_MODE = {"off": 0, "cancellation": 1, "awareness": 2}
ANC_LEVEL = {"normal": 0, "comfort": 1, "ultra": 2, "dynamic": 3}


def set_anc_mode(mode: str) -> Packet:
    m = ANC_MODE[mode]
    return Packet.write(0x2B, 0x04, [(1, bytes([m, 0x00 if m == 0 else 0xFF]))])


def set_anc_level(level: str, active_mode: int = 1) -> Packet:
    return Packet.write(0x2B, 0x04, [(1, bytes([active_mode, ANC_LEVEL[level]]))])


def req_double_tap() -> Packet:
    return Packet.read(0x01, 0x20, [1, 2])


def req_triple_tap() -> Packet:
    return Packet.read(0x01, 0x26, [1, 2])


def req_long_tap() -> Packet:
    return Packet.read(0x2B, 0x17, [1, 2])


def req_long_tap_anc_cycle() -> Packet:
    return Packet.read(0x2B, 0x19, [1, 2])


def req_equalizer() -> Packet:
    return Packet.read(0x2B, 0x4A, [1, 2, 3, 4, 5, 6, 7, 8])


def req_low_latency() -> Packet:
    return Packet.read(0x2B, 0x6C, [2])


def parse_battery(p: Packet) -> dict:
    out: dict = {}
    g = p.param(1)
    if g is not None and len(g) == 1:
        out["min"] = g[0]
    lrc = p.param(2)
    if lrc is not None and len(lrc) == 3:
        out["left"], out["right"], out["case"] = lrc[0], lrc[1], lrc[2]
    ch = p.param(3)
    if ch is not None and len(ch) == 3:
        out["charging"] = {"left": ch[0] == 1, "right": ch[1] == 1, "case": ch[2] == 1}
    return out


def parse_anc(p: Packet) -> dict:
    v = p.param(1)
    if v is None or len(v) != 2:
        return {}
    level, mode = v[0], v[1]
    return {"mode": {0: "off", 1: "cancellation", 2: "awareness"}.get(mode, mode), "level_raw": level}


def is_write_ack(p: Packet) -> bool:
    """Generic success ACK: param 0x7F = 0x000186A0 (100000)."""
    v = p.param(0x7F)
    return v is not None and int.from_bytes(v, "big") == 100000


# --------------------------------------------------------------------------
# Self-tests
# --------------------------------------------------------------------------

# Known-good frames captured from real devices (OpenFreebuds / FreeBuddy test suites)
KNOWN_GOOD = [
    "5a0009000108010002000300fbb9",                              # battery read rq
    "5a0014000108010140020310203003030001000402140a1461",        # battery resp (synthetic-ish)
    "5a0009000108010140030100ed2e",                              # battery resp legacy
    "5a001000012701015a02035a640f0303000001bed9",                # battery push (FreeBuddy doc)
    "5a0005002b6c0200b820",                                      # low latency read rq
    "5a0006002b6c020100ed60",                                    # low latency read resp (off)
    "5a0006002b6c010101a411",                                    # low latency write on
    "5a0009002b6c7f04000186a0a497",                              # generic ACK
    "5a0005002b110100772a",                                      # auto-pause read rq
    "5a0006002b11010100cfc3",                                    # auto-pause resp
    "5a0006002b10010101a956",                                    # auto-pause write on
    "5a0009002b107f04000186a0729d",                              # ACK
    "5a0007002b1f01000200328a",                                  # swipe read rq
    "5a000a002b1f010100030200ff9e79",                            # swipe resp
    "5a0009002b1e0101ff0201ff9d9b",                              # swipe write off
    "5a0006002b1e030100754d",                                    # swipe write resp
    "5a000700012001000200e897",                                  # double tap read rq
    "5a0017000120010101020102030501070200ff0401ff060200ffcf60",  # double tap resp
    "5a000600011f01010203c1",                                    # double tap write L=next
    "5a000600011f0301004de3",                                    # write resp
    "5a000600011f040100c873",                                    # double tap in-call=answer
    "5a000600011f060100a613",                                    # write resp
    "5a0007002b170100020030a7",                                  # long tap read rq
    "5a001f002b1701010a02010a030d000102030405060708090a0e0f040100060200ff520c",
    "5a0007002b1901000200ff0f",                                  # long tap ANC cycle read rq
    "5a0015002b19010102020102030a0102030405060708090a7d45",
    "5a0006002b180201042560",                                    # set R cycle off/aw
    "5a0006002b180301027296",
    "5a0006002b160101ff801e",                                    # set L long tap off
    "5a0006002b16030100f08e",
    "5a0007002b04010201ffffec",                                  # set ANC on (FreeBuddy test)
]


def _self_test() -> None:
    # 1) Every known-good frame must parse with valid CRC and re-encode identically
    for h in KNOWN_GOOD:
        raw = bytes.fromhex(h)
        p = Packet.from_bytes(raw)
        assert p.to_bytes() == raw, (h, p.to_bytes().hex())

    # 2) Builders produce the captured request bytes
    assert req_battery().to_bytes().hex() == "5a0009000108010002000300fbb9"
    assert req_low_latency().to_bytes().hex() == "5a0005002b6c0200b820"
    assert req_double_tap().to_bytes().hex() == "5a000700012001000200e897"
    assert req_long_tap().to_bytes().hex() == "5a0007002b170100020030a7"
    assert req_long_tap_anc_cycle().to_bytes().hex() == "5a0007002b1901000200ff0f"
    assert set_anc_mode("cancellation").to_bytes() == bytes([90, 0, 7, 0, 43, 4, 1, 2, 1, 255, 255, 236])
    assert Packet.write(0x01, 0x1F, [(1, 2)]).to_bytes().hex() == "5a000600011f01010203c1"
    assert Packet.write(0x2B, 0x16, [(1, -1)]).to_bytes().hex() == "5a0006002b160101ff801e"

    # 3) Parsers
    b = parse_battery(Packet.from_bytes(bytes.fromhex("5a001000012701015a02035a640f0303000001bed9")))
    assert b == {"min": 90, "left": 90, "right": 100, "case": 15,
                 "charging": {"left": False, "right": False, "case": True}}, b
    assert is_write_ack(Packet.from_bytes(bytes.fromhex("5a0009002b6c7f04000186a0a497")))

    # 4) Stream reassembly: split + concatenated + leading garbage
    d = StreamDecoder()
    s = bytes.fromhex("ff00" + "5a0006002b6c020100ed60" + "5a0009002b6c7f04000186a0a497")
    got = d.feed(s[:7]) + d.feed(s[7:20]) + d.feed(s[20:])
    assert [str(x) for x in got] == ["2b6c [2=00]", "2b6c [127=000186a0]"], [str(x) for x in got]

    # 5) CRC check value for CRC-16/XMODEM ("123456789" -> 0x31C3)
    assert crc16_xmodem(b"123456789") == 0x31C3

    print("all self-tests passed")
    print()
    print("Worked examples:")
    for name, pkt in [
        ("battery read", req_battery()),
        ("ANC read", req_anc()),
        ("ANC set off", set_anc_mode("off")),
        ("ANC set cancellation", set_anc_mode("cancellation")),
        ("ANC set awareness", set_anc_mode("awareness")),
        ("ANC level dynamic (while ANC on)", set_anc_level("dynamic")),
        ("device info read", req_device_info()),
        ("triple tap read", req_triple_tap()),
        ("EQ read", req_equalizer()),
        ("EQ set preset 2 (bass)", Packet.write(0x2B, 0x49, [(1, 2)])),
        ("low latency on", Packet.write(0x2B, 0x6C, [(1, 1)])),
    ]:
        raw = pkt.to_bytes()
        print(f"  {name:34s} {raw.hex(' ')}   crc={raw[-2:].hex()}")


if __name__ == "__main__":
    _self_test()
