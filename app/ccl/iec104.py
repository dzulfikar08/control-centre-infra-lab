"""Minimal IEC 60870-5-104 (APCI + ASDU) codec: just enough for the lab's outstations and master.

Supported ASDU types:
  M_SP_NA_1 (1)   single-point status      (fault indicators, protection trip flags)
  M_DP_NA_1 (3)   double-point status      (breaker / switch positions: 1=OFF/open, 2=ON/closed)
  M_ME_NC_1 (13)  measured value, float    (kV, MW, Mvar, A, %, Hz)
  C_DC_NA_1 (46)  double command           (open/close a switch, direct execute)
  C_IC_NA_1 (100) general interrogation

Flow control: the outstation honours k=12 (max unconfirmed I-frames) and t1=15 s (close the
connection if they stay unconfirmed); the master confirms every w=8 frames.
Deliberately NOT implemented (a real stack such as lib60870 does these): t2/t3 timers,
time-tagged types, select-before-operate,
redundancy groups, TLS (IEC 62351-3). The lab protects the link with network policy instead
and says so in docs/06.
"""
import struct

START = 0x68
U_STARTDT_ACT, U_STARTDT_CON = 0x07, 0x0B
U_STOPDT_ACT, U_STOPDT_CON = 0x13, 0x23
U_TESTFR_ACT, U_TESTFR_CON = 0x43, 0x83

M_SP_NA_1, M_DP_NA_1, M_ME_NC_1, C_DC_NA_1, C_IC_NA_1 = 1, 3, 13, 46, 100
COT_SPONT, COT_INTERROGATED, COT_ACT, COT_ACTCON, COT_ACTTERM = 3, 20, 6, 7, 10
COT_UNKNOWN_IOA = 47
K_WINDOW, T1_S = 12, 15.0
DP_OFF, DP_ON = 1, 2

_OBJ_SIZE = {M_SP_NA_1: 1, M_DP_NA_1: 1, M_ME_NC_1: 5, C_DC_NA_1: 1, C_IC_NA_1: 1}


def u_frame(code: int) -> bytes:
    return bytes([START, 4, code, 0, 0, 0])


def s_frame(recv_seq: int) -> bytes:
    return bytes([START, 4, 1, 0]) + struct.pack("<H", recv_seq << 1)


def i_frame(send_seq: int, recv_seq: int, asdu_bytes: bytes) -> bytes:
    return bytes([START, 4 + len(asdu_bytes)]) + struct.pack("<HH", send_seq << 1, recv_seq << 1) + asdu_bytes


def asdu(type_id: int, cot: int, ca: int, objects: list[tuple[int, bytes]], negative: bool = False) -> bytes:
    head = struct.pack("<BBBBH", type_id, len(objects), cot | (0x40 if negative else 0), 0, ca)
    return head + b"".join(struct.pack("<I", ioa)[:3] + body for ioa, body in objects)


def float_obj(ioa: int, value: float, invalid: bool = False):
    return ioa, struct.pack("<fB", value, 0x80 if invalid else 0)


def single_obj(ioa: int, on: bool):
    return ioa, bytes([1 if on else 0])


def double_obj(ioa: int, closed: bool):
    return ioa, bytes([DP_ON if closed else DP_OFF])


def parse_asdu(data: bytes) -> dict:
    type_id, vsq, cot, _orig, ca = struct.unpack("<BBBBH", data[:6])
    n, body, objs = vsq & 0x7F, data[6:], []
    size = _OBJ_SIZE.get(type_id)
    if size is None:
        return {"type": type_id, "cot": cot & 0x3F, "neg": bool(cot & 0x40), "ca": ca, "objects": []}
    for i in range(n):
        off = i * (3 + size)
        ioa = int.from_bytes(body[off:off + 3], "little")
        raw = body[off + 3:off + 3 + size]
        if type_id == M_ME_NC_1:
            val = struct.unpack("<f", raw[:4])[0]
        elif type_id == M_SP_NA_1:
            val = bool(raw[0] & 1)
        elif type_id in (M_DP_NA_1, C_DC_NA_1):
            val = raw[0] & 3          # 1 = off/open, 2 = on/closed
        else:
            val = raw[0]
        objs.append((ioa, val))
    return {"type": type_id, "cot": cot & 0x3F, "neg": bool(cot & 0x40), "ca": ca, "objects": objs}


def read_frame(sock) -> tuple[str, object, int]:
    """Return ('U', code, 0) | ('S', 0, ack) | ('I', asdu_bytes, ack). ack = peer's receive sequence number,
    i.e. how many of OUR I-frames the peer has confirmed (used for the k window)."""
    hdr = _recv_exact(sock, 2)
    if hdr[0] != START:
        raise ValueError("bad start byte")
    body = _recv_exact(sock, hdr[1])
    c1 = body[0]
    if c1 & 3 == 3:
        return "U", c1, 0
    if c1 & 3 == 1:
        return "S", 0, struct.unpack("<H", body[2:4])[0] >> 1
    return "I", body[4:], struct.unpack("<H", body[2:4])[0] >> 1


def _recv_exact(sock, n: int) -> bytes:
    buf = b""
    while len(buf) < n:
        chunk = sock.recv(n - len(buf))
        if not chunk:
            raise ConnectionError("closed")
        buf += chunk
    return buf
