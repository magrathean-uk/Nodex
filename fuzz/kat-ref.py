#!/usr/bin/env python3
"""Reference values for `NODEX_FUZZ_KAT=selftest <bin>/openssh-key`: bcrypt_pbkdf and AES-256-CTR, computed with the
python `bcrypt` and `cryptography` packages, which must be installed. Prints MATCH or DIFFER per line. Exits with 1 when
a line differs, when its value is missing, or when nothing was compared.
Usage: NODEX_FUZZ_KAT=selftest /work/fuzz-nodex/bin/openssh-key | python3 -I fuzz/kat-ref.py
"""
import sys

import bcrypt
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes

compared = 0
differed = 0


def check(label, got, want):
    global compared, differed
    compared += 1
    if got == want:
        print(label, "MATCH")
    else:
        differed += 1
        print(label, "DIFFER want " + want)


salt = bytes(range(1, 17))
for line in sys.stdin:
    parts = line.split()
    if not parts:
        continue
    if parts[0] == "bcrypt":
        rounds = int(parts[1].split("=")[1])
        length = int(parts[2].split("=")[1])
        want = bcrypt.kdf(b"fuzz", salt, length, rounds, ignore_few_rounds=True).hex()
        check(line.strip()[:48], "".join(parts[3:4]), want)
    elif parts[0] == "aes256ctr":
        key, iv = bytes(range(32)), bytes(0xF0 + i for i in range(16))
        want = Cipher(algorithms.AES(key), modes.CTR(iv)).encryptor().update(bytes(80)).hex()
        check("aes256ctr keystream", "".join(parts[2:3]), want)

if not compared:
    print("nothing was compared", file=sys.stderr)
sys.exit(1 if differed or not compared else 0)
