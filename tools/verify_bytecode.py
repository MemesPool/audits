#!/usr/bin/env python3
"""Compare deployed runtime bytecode on Elysium with the bytecode compiled from poc/src.

Immutable slots are masked on both sides and their deployed values are printed, so the
check proves the deployed code is the reviewed code and shows what the immutables hold.

Usage (after `forge build` in poc/):
    python3 tools/verify_bytecode.py [rpc_url]
"""
import json
import subprocess
import sys
from pathlib import Path

RPC = sys.argv[1] if len(sys.argv) > 1 else "https://rpc.elysium.kinetiq.xyz"
ROOT = Path(__file__).resolve().parent.parent
TARGETS = {
    "FeeTierHook": "0x24DB6c3058E518Df626d07A79d7707Cbd804e000",
    "LaunchStageVerifier": "0xaB249c3bf80027139f5318350E9bC6d33f12D7f3",
}


def onchain_code(addr: str) -> bytes:
    out = subprocess.run(["cast", "code", addr, "--rpc-url", RPC], check=True, capture_output=True, text=True)
    return bytes.fromhex(out.stdout.strip()[2:])


def main() -> int:
    failed = False
    for name, addr in TARGETS.items():
        art = json.loads((ROOT / "poc" / "out" / f"{name}.sol" / f"{name}.json").read_text())
        dep = art["deployedBytecode"]
        local = bytearray(bytes.fromhex(dep["object"][2:]))
        chain = bytearray(onchain_code(addr))
        imm = []
        for refs in dep.get("immutableReferences", {}).values():
            for r in refs:
                imm.append((r["start"], r["length"]))
        values = set()
        for start, length in imm:
            if start + length <= len(chain):
                values.add(chain[start:start + length].hex())
            local[start:start + length] = b"\x00" * length
            if start + length <= len(chain):
                chain[start:start + length] = b"\x00" * length
        same = local == chain
        failed |= not same
        print(f"{name} at {addr}: {len(chain)} bytes on chain, {len(local)} bytes compiled, "
              f"{len(imm)} immutable slots, match={same}")
        for v in sorted(values):
            print(f"  immutable value: 0x{v}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
