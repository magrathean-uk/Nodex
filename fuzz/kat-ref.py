#!/usr/bin/env python3
"""Reference values for `NODEX_FUZZ_KAT=selftest <bin>/openssh-key`: bcrypt_pbkdf and AES-256-CTR, computed with the
python `bcrypt` and `cryptography` packages, which must be installed. Prints MATCH or DIFFER per line.
Usage: NODEX_FUZZ_KAT=selftest /work/fuzz-nodex/bin/openssh-key | python3 -I fuzz/kat-ref.py
"""
import sys

import bcrypt
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes

salt = bytes(range(1, 17))
for line in sys.stdin:
    parts = line.split()
    if not parts:
        continue
    if parts[0] == "bcrypt":
        rounds = int(parts[1].split("=")[1])
        length = int(parts[2].split("=")[1])
        want = bcrypt.kdf(b"fuzz", salt, length, rounds, ignore_few_rounds=True).hex()
        print(line.strip()[:48], "MATCH" if parts[3] == want else "DIFFER want " + want)
    elif parts[0] == "aes256ctr":
        key, iv = bytes(range(32)), bytes(0xF0 + i for i in range(16))
        want = Cipher(algorithms.AES(key), modes.CTR(iv)).encryptor().update(bytes(80)).hex()
        print("aes256ctr keystream", "MATCH" if parts[2] == want else "DIFFER want " + want)
