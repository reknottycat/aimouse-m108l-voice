"""Decode observed AiMouse M108L HID audio packets into signed 16-bit PCM.

A packet is 121 bytes: A5 77 41, sequence, IMA step index,
16-bit big-endian predictor, followed by 114 bytes of IMA ADPCM (high
nibble first). The predictor/index in each packet initialize that packet.
This is based on one local sample and should be validated on real hardware.
"""
from __future__ import annotations

import struct
from collections.abc import Iterable

INDEX = (-1, -1, -1, -1, 2, 4, 6, 8, -1, -1, -1, -1, 2, 4, 6, 8)
STEP = (
    7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31,
    34, 37, 41, 45, 50, 55, 60, 66, 73, 80, 88, 97, 107, 118,
    130, 143, 157, 173, 190, 209, 230, 253, 279, 307, 337, 371,
    408, 449, 494, 544, 598, 658, 724, 796, 876, 963, 1060,
    1166, 1282, 1411, 1552, 1707, 1878, 2066, 2272, 2499, 2749,
    3024, 3327, 3660, 4026, 4428, 4871, 5358, 5894, 6484, 7132,
    7845, 8630, 9493, 10442, 11487, 12635, 13899, 15289, 16818,
    18500, 20350, 22385, 24623, 27086, 29794, 32767,
)
SAMPLE_RATE = 16000


def decode_packet(packet: bytes) -> bytes:
    """Return 228 little-endian PCM samples or raise ValueError for non-audio."""
    if len(packet) != 121 or packet[:3] != b"\xa5\x77\x41" or packet[4] > 88:
        raise ValueError("not a supported AiMouse audio packet")
    index = packet[4]
    predictor = int.from_bytes(packet[5:7], "big", signed=True)
    samples: list[int] = []
    for byte in packet[7:]:
        for nibble in (byte >> 4, byte & 15):
            step = STEP[index]
            delta = step >> 3
            if nibble & 4:
                delta += step
            if nibble & 2:
                delta += step >> 1
            if nibble & 1:
                delta += step >> 2
            predictor += -delta if nibble & 8 else delta
            predictor = max(-32768, min(32767, predictor))
            index = max(0, min(88, index + INDEX[nibble]))
            samples.append(predictor)
    return struct.pack(f"<{len(samples)}h", *samples)


def decode_packets(packets: Iterable[bytes]) -> bytes:
    return b"".join(decode_packet(p) for p in packets)
