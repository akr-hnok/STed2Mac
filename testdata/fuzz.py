#!/usr/bin/env python3
"""Lightweight mutation fuzzing for the STed2 RCP/SMF parsers.

Mutates seed files (bit flips, byte sets, truncation, chunk deletion)
and runs the ASan/UBSan harnesses on each mutant, recording crashes.
"""
import os, random, subprocess, sys, hashlib

random.seed(20261111)
WORK = os.path.dirname(os.path.abspath(__file__))
FUZZDIR = os.path.join(WORK, "fuzz_corpus")
os.makedirs(FUZZDIR, exist_ok=True)

RCP_HARNESS = os.path.join(WORK, "test_rcp_load_asan")
MID_HARNESS = os.path.join(WORK, "test_mid_balance_asan")

SEEDS_RCP = [os.path.join(WORK, "APPLE.RCP")]
SEEDS_MID = [os.path.join(WORK, f) for f in
             ["d-groove.mid", "g-train.mid", "morning.mid",
              "nacht.mid", "same.mid", "solvejg.mid"]]

N_MUTANTS = int(sys.argv[1]) if len(sys.argv) > 1 else 400


def mutate(data: bytes) -> bytes:
    b = bytearray(data)
    for _ in range(random.randint(1, 12)):
        op = random.random()
        if not b:
            break
        pos = random.randrange(len(b))
        if op < 0.4:
            b[pos] ^= 1 << random.randrange(8)          # bit flip
        elif op < 0.6:
            b[pos] = random.randrange(256)              # random byte
        elif op < 0.7:
            b[pos] = random.choice([0, 0xFF, 0x7F, 0x80])  # edge values
        elif op < 0.8 and len(b) > 100:                 # delete chunk
            del b[pos:pos + random.randint(1, 512)]
        elif op < 0.9:                                  # truncate
            b = b[:pos]
        else:                                           # insert chunk
            chunk = os.urandom(random.randint(1, 64))
            b[pos:pos] = chunk
    return bytes(b)


def run_one(harness, path):
    try:
        r = subprocess.run([harness, path], capture_output=True,
                           timeout=20)
    except subprocess.TimeoutExpired:
        return ("TIMEOUT", "")
    out = (r.stdout + r.stderr).decode("utf-8", "replace")
    #  Only sanitizer reports or abnormal termination (signal) count as
    #  crashes; a clean non-zero exit means the parser rejected the file.
    if r.returncode < 0 or "ERROR: AddressSanitizer" in out \
            or "ERROR: UndefinedBehaviorSanitizer" in out \
            or "runtime error:" in out:
        # keep only the interesting lines
        lines = [ln for ln in out.splitlines()
                 if "ERROR" in ln or "runtime error" in ln
                 or "SUMMARY" in ln or "#" in ln[:3]]
        return ("CRASH", "\n".join(lines[:15]))
    return ("OK", "")


def fuzz(harness, seeds, tag):
    crashes = []
    seen = set()
    for i in range(N_MUTANTS):
        seed = random.choice(seeds)
        with open(seed, "rb") as f:
            data = f.read()
        m = mutate(data)
        h = hashlib.sha1(m).hexdigest()[:12]
        if h in seen:
            continue
        seen.add(h)
        path = os.path.join(FUZZDIR, f"{tag}_{h}")
        with open(path, "wb") as f:
            f.write(m)
        status, detail = run_one(harness, path)
        if status != "OK":
            crashes.append((path, status, detail))
        else:
            os.unlink(path)
    return crashes


def main():
    total = []
    total += fuzz(RCP_HARNESS, SEEDS_RCP, "rcp")
    total += fuzz(MID_HARNESS, SEEDS_MID, "mid")
    print(f"\n=== fuzzing done: {len(total)} crashing/hanging inputs kept in {FUZZDIR} ===")
    for path, status, detail in total[:10]:
        print(f"\n--- {os.path.basename(path)} [{status}] ---")
        print(detail)
    return 1 if total else 0


if __name__ == "__main__":
    sys.exit(main())
