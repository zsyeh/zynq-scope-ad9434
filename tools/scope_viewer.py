#!/usr/bin/env python3
"""
tools/scope_viewer.py
Host oscilloscope viewer & loopback test client for the Dual AD9434 500 MSPS
Zynq-7020 oscilloscope binary TCP streaming protocol.

Usage:
  # Local loopback self-test (no hardware required):
  python3 tools/scope_viewer.py --sim --frames 3

  # Connect to Zynq board (or scope_net_server --sim):
  python3 tools/scope_viewer.py --host 192.168.1.10 --port 5050
"""

import argparse
import math
import socket
import struct
import sys

FRAME_MAGIC = 0x53435045
HDR_FMT = "<IBBBBIIIIII"
HDR_SIZE = struct.calcsize(HDR_FMT)


def recv_exact(sock: socket.socket, n: int) -> bytes:
    buf = bytearray()
    while len(buf) < n:
        chunk = sock.recv(n - len(buf))
        if not chunk:
            raise ConnectionError("Socket closed by peer")
        buf.extend(chunk)
    return bytes(buf)


def parse_frame(hdr_bytes: bytes, payload: bytes):
    (magic, ch_mask, trig_sub, decim_mode, flags,
     fs_hz, decim_ratio, n_samples, trig_freq_hz, seq_num, _) = struct.unpack(HDR_FMT, hdr_bytes)
    if magic != FRAME_MAGIC:
        raise ValueError(f"Bad frame magic: 0x{magic:08X}")
    fmt = f"<{n_samples}H"
    ch_bytes = n_samples * 2
    off = 0
    ch1 = ch2 = None
    if ch_mask & 0x1:
        ch1 = struct.unpack_from(fmt, payload, off)
        off += ch_bytes
    if ch_mask & 0x2:
        ch2 = struct.unpack_from(fmt, payload, off)
    return {
        "seq": seq_num,
        "ch_mask": ch_mask,
        "trig_sub": trig_sub,
        "decim_mode": decim_mode,
        "flags": flags,
        "fs_hz": fs_hz,
        "decim_ratio": decim_ratio,
        "n_samples": n_samples,
        "trig_freq_hz": trig_freq_hz,
        "ch1": ch1,
        "ch2": ch2,
    }


def make_sim_frame(seq: int, n_samples: int = 1024, fs_hz: int = 500_000_000):
    hdr = struct.pack(
        HDR_FMT, FRAME_MAGIC, 0x03, seq & 3, 0, 0,
        fs_hz, 1, n_samples, 1_000_000, seq, 0
    )
    ch1 = [int(2048 + 1600 * math.sin(2 * math.pi * 1e6 * (i / fs_hz) + 0.1 * seq)) for i in range(n_samples)]
    ch2 = [int(2048 + 1400 * math.cos(2 * math.pi * 2e6 * (i / fs_hz) + 0.1 * seq)) for i in range(n_samples)]
    payload = struct.pack(f"<{n_samples}H", *ch1) + struct.pack(f"<{n_samples}H", *ch2)
    return hdr, payload


def summarize(frame):
    c1 = frame["ch1"]
    c2 = frame["ch2"]
    s1 = f"CH1[min={min(c1)}, max={max(c1)}, avg={sum(c1)/len(c1):.1f}]" if c1 else "CH1=OFF"
    s2 = f"CH2[min={min(c2)}, max={max(c2)}, avg={sum(c2)/len(c2):.1f}]" if c2 else "CH2=OFF"
    print(f"Frame #{frame['seq']:04d} | Fs={frame['fs_hz']/1e6:.0f} MSPS | Decim={frame['decim_ratio']}x "
          f"| TrigSub={frame['trig_sub']} | Freq={frame['trig_freq_hz']} Hz | {s1} | {s2}")


def main():
    ap = argparse.ArgumentParser(description="Dual AD9434 Oscilloscope Viewer")
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=5050)
    ap.add_argument("--frames", type=int, default=5, help="Number of frames to capture (0=unlimited)")
    ap.add_argument("--sim", action="store_true", help="Run local loopback protocol self-test")
    ap.add_argument("--plot", action="store_true", help="Plot last captured frame using matplotlib")
    args = ap.parse_args()

    last_frame = None
    if args.sim:
        for seq in range(args.frames):
            hdr, payload = make_sim_frame(seq)
            last_frame = parse_frame(hdr, payload)
            summarize(last_frame)
    else:
        with socket.create_connection((args.host, args.port), timeout=5.0) as sock:
            count = 0
            while args.frames == 0 or count < args.frames:
                hdr = recv_exact(sock, HDR_SIZE)
                _, ch_mask, _, _, _, _, _, n_samples, _, _, _ = struct.unpack(HDR_FMT, hdr)
                n_ch = (1 if (ch_mask & 1) else 0) + (1 if (ch_mask & 2) else 0)
                payload = recv_exact(sock, n_ch * n_samples * 2)
                last_frame = parse_frame(hdr, payload)
                summarize(last_frame)
                count += 1

    if args.plot and last_frame:
        import matplotlib.pyplot as plt
        n = last_frame["n_samples"]
        dt_ns = 1e9 * last_frame["decim_ratio"] / last_frame["fs_hz"]
        t = [(i - last_frame["trig_sub"]) * dt_ns for i in range(n)]
        plt.figure(figsize=(10, 5))
        if last_frame["ch1"]:
            plt.plot(t, last_frame["ch1"], label="CH1 (ADCI)")
        if last_frame["ch2"]:
            plt.plot(t, last_frame["ch2"], label="CH2 (ADII)")
        plt.xlabel("Time (ns)")
        plt.ylabel("ADC Code (12-bit)")
        plt.title(f"Dual AD9434 Capture @ {last_frame['fs_hz']/1e6:.0f} MSPS")
        plt.legend()
        plt.grid(True)
        plt.tight_layout()
        plt.show()


if __name__ == "__main__":
    sys.exit(main())
