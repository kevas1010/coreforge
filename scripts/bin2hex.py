#!/usr/bin/env python3
"""Convert a flat binary into the one-word-per-line hex file $readmemh reads.

Usage: bin2hex.py input.bin output.hex
Words are little-endian, matching RISC-V memory order.
"""
import sys


def main() -> None:
    src, dst = sys.argv[1], sys.argv[2]
    data = open(src, "rb").read()
    data += b"\0" * (-len(data) % 4)
    with open(dst, "w") as f:
        for i in range(0, len(data), 4):
            f.write(f"{int.from_bytes(data[i:i + 4], 'little'):08x}\n")


if __name__ == "__main__":
    main()
