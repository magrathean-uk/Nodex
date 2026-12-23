# Nodex fuzzing

Coverage-guided libFuzzer harnesses for the Nodex parsers. Built with the swift.org Linux toolchain
(`-sanitize=fuzzer,address`) on a Linux build machine; nothing here is needed by the app build. No product code was
changed.

## Targets

| target | product code | oracles | input cap |
|---|---|---|---|
| `openssh-key` | `OpenSSHKeyParser`, `RSAKeySupport`, `BcryptKDF` (and the C `CBcrypt`) | `parse(String)` equals `parse(Data)`; an encrypted key never parses without a passphrase; `parseKeyVariants` and `parseSigner` agree with `parse`; a non-RSA signer signs; no crash, no huge allocation | 8 KiB (bcrypt rounds in the key text are clamped to 2, the product cap is 1024) |
| `ssh-agent` | `AgentProtocol`, `AgentServerHandler` | wire mode: reader checked against an array model, writer round trip; stream mode: input through an `EmbeddedChannel` whole and chunked, exactly one well-formed reply (type 5 or 6) per complete frame, reply bytes independent of chunking | 4 KiB (the handler has a 1 MiB frame cap; message types 11 and 13 are rewritten to an unknown type because they spawn a `Task`) |
| `nodex-parsers` | every function in `Parsers.swift` | no crash, deterministic, CPU usage finite and within 0...100, sizes not negative | 8 KiB |
| `nodex-core-output` | `NodexCore` output parsers and policies (sectioned, Docker, sensors, capability probe, systemd, storage, security updates, auto discovery, uptime, Prometheus, Glances, command status, network stream frames, incremental UTF-8, bounded buffer) | no crash, chunk independence for the stream parser and decoder, buffer cap respected | 8 KiB |
| `nodex-core-input` | shell quoting, name validators and command builders, tmux and sudo wrappers, redaction, SSH config import policy, tags, fingerprint | `ShellArgument.quote` round trips through a POSIX word lexer, builders produce the expected word shape, redaction deterministic, ports within range | 4 KiB |

Not covered: the hybrid post-quantum key exchange (swift-crypto 3.15.1 has no `MLKEM768`; the Termex campaign covers
the same package) and anything that needs Apple frameworks (Keychain, UIKit).

## How the build works

The sources under test are symlinked, not copied, so the harnesses always compile the product files unchanged.

- `make-links.sh` creates the symlinks (gitignored) and extracts the model types that `Parsers.swift` needs from
  `Nodex/Models/Models.swift` into `Sources/NodexParsersLib/Models.swift` (the rest of that file needs Apple Security).
- `Package.swift` is a fuzz-only SwiftPM package. Shim modules: `CommonCrypto` (AES-CTR over swift-crypto) and `os`
  (no-op `Logger`). `CBcrypt` is built with `-fsanitize=fuzzer-no-link,address`. `NodexSSH` is imported with
  `-import-module CBcrypt` (this stands in for the app bridging header) and `NodexCore` with
  `-import-module CoreFoundation`.
- `hostman-build.sh` installs or reuses the Swift toolchain (`/work/fuzz-swift-toolchain`), builds in release mode and
  copies binaries to `$FZ/bin/<target>` (`FZ` defaults to `/work/fuzz-nodex`). It is idempotent. `FUZZ_TARGETS`
  selects a subset.
- `stage.sh <dir>` copies only what the fuzz build needs into a small Git repository, for a build machine without a
  full checkout.
- Architecture neutral: nothing is x86 specific, the same script runs in a `swift:6.4-noble` container on aarch64.

Run on a Linux machine with Swift 6.4, from the repository root or from a stage folder. Set `FZ` to a writable output
folder if `/work` does not exist:

```sh
bash fuzz/hostman-build.sh
bash fuzz/smoke.sh     # 60 s per target, CPUs 2-3
```

## Campaign

`campaign.tsv`: `target`, `workers` (relative weights out of 8), `max_len`, `timeout_s`, `rss_mb` (3072 for all).

Flags worth knowing:

- `nodex-core-input` sets `detect_leaks=0` via `__asan_default_options`: swift-corelibs-foundation leaves
  `NSRegularExpression` allocations unreachable on Linux (the redaction code builds regexes per call), so LeakSanitizer
  reports them although RSS stays flat. The first report is kept as `crashes-smoke/nodex-core-input/leak-*`.
- `NODEX_FUZZ_KAT=<dir>` makes `openssh-key` run one file per key from `<dir>` and print the result;
  `NODEX_FUZZ_KAT=selftest` prints BcryptKDF and AES-256-CTR known answers, which `kat-ref.py` checks against python
  `bcrypt` and `cryptography`.

## Seeds and dictionaries

`seeds/<target>/` is synthesised (`seedgen.py`, plus the `seedgen` Swift executable for ssh-agent session-bind seeds
with real signatures). Keys come from `ssh-keygen` with throwaway passphrases; nothing is real. Dictionaries are in
`dicts/`. Seed total is about 700 KB, each file under 64 KB.

## Findings from the 60 s smoke runs

All reproduce with the committed files. Replace `$FZ` with `/work/fuzz-nodex`.

1. **`bcrypt_pbkdf` was not bcrypt_pbkdf (true product bug, high; fixed).** `bcrypt-kdf.c` includes `blf.h`, which
   includes `bcrypt.h`, which defines `BCRYPT_WORDS 6`. The `#ifndef BCRYPT_WORDS` guard in `bcrypt-kdf.c` then skipped
   its own `8`, so the KDF hashed a 24-byte block and a truncated magic string instead of 32 bytes. Almost every
   combination (including the `ssh-keygen` default of 16 rounds) gave the wrong key, so such encrypted keys failed to
   decrypt in the app as if the passphrase were wrong. `bcrypt-kdf.c` now sets its own value. Check:
   `NODEX_FUZZ_KAT=selftest $FZ/bin/openssh-key | python3 -I fuzz/kat-ref.py` prints MATCH on every row;
   `BcryptKeyDerivationTests` in `QA/LogicChecks` holds known answers.
2. **`ShellArgument.quote` did not escape a single quote followed by a combining mark (true bug, high, shell
   injection; fixed).** It escaped with `replacingOccurrences(of: "'", ...)`, which matches whole characters, so `'` +
   U+0329 was left as is and closed the quoting: `x'` + U+0329 + `;id;'` quoted to `'x'` U+0329 `;id;''`, which a shell
   runs as `x` then `id`. The same text broke `HardenedCommandBuilder.tmuxSendLiteral`, the other builders that take
   free text and `TmuxWorkspacePolicyLogic.shellQuoted`. The quoting now works on Unicode scalars and the harness checks
   these texts. Repro: `$FZ/bin/nodex-core-input fuzz/crashes-smoke/nodex-core-input/quote-combining-mark`
   (the first two bytes, `AA`, are the harness selector).
3. **Int64 overflow traps in `Parsers.swift` (true bug, medium; fixed).** Arithmetic on parsed sizes and counters
   trapped on large inputs: `crashes-smoke/nodex-parsers/crash-89146b4732589ff5f38e3fb82ee2b30b75bd96aa`,
   `lsblk-size-overflow`, `meminfo-overflow` (inputs read from remote hosts, so a hostile server could crash the app).
   Reproduce: `$FZ/bin/nodex-parsers fuzz/crashes-smoke/nodex-parsers/<file>`. A fourth input (`df` used size) hit the
   same kind of overflow and is not kept.
4. **`CFGetTypeID` missing on Linux (portability; fixed).** `NodexCore` called it without a Linux guard and now has
   one; the `CoreFoundation` import of the fuzz build is left over from that.
5. **Termex finding does not apply.** `OpenSSHKeyParser.parseHeader` here only accepts one key before reserving, so the
   huge key count cannot allocate (`seeds/openssh-key/synthetic-huge-count` returns `invalidFormat`).

Harness-side issue found during smoke: the leak report in `nodex-core-input` (see the flag above).

## Smoke results (60 s, `taskset -c 2-3`, seeds and dictionary, on a Linux build machine)

After a clean build (build, bin and cache dirs removed first). Peak RSS about 500 MB per target.

| target | exec/s | cov | ft | corpus | crashes |
|---|---|---|---|---|---|
| openssh-key | 412 | 1412 | 2632 | 128 / 91 KB | 0 |
| ssh-agent | 2532 | 1625 | 4770 | 287 / 60 KB | 0 |
| nodex-parsers | 859 | 2424 | 8600 | 1105 / 374 KB | 0 |
| nodex-core-output | 459 | 1535 | 4939 | 716 / 189 KB | 0 |
| nodex-core-input | 398 | 1150 | 3596 | 450 / 42 KB | 0 |

`nodex-core-input` ran with a guard for finding 2, which is gone now. Rates vary with the box load (the first runs of the
same binaries were 202 to 1498 exec/s).

## Reproducing a crash file

```sh
$FZ/bin/<target> path/to/crash-file          # runs once, prints the sanitizer report
$FZ/bin/<target> -runs=1 path/to/crash-file
```

Product-code changes: none.

## Known-crash guards (`FUZZ_STRICT`)
Crashes that are already written up and are not Nodex defects must not eat campaign cores, so each is guarded in the
harness, on by default. `FUZZ_STRICT=1` switches the guards off to reproduce them.

| Guard | Harness | Default | `FUZZ_STRICT=1` | Repro |
|---|---|---|---|---|
| Foundation (linux, swift 6.4.3, x86 and arm64): `localizedCaseInsensitiveCompare` / `localizedStandardCompare` free a stack buffer (ASan bad-free in `_CFCompareStringsWithLocale`) when strings hold long runs of collation-ignorable characters, not only NUL/BEL: DEL (U+007F) does it too (KNOWN-CRASHES #15, widened as #21). Callers: `ServerMetadataPolicy.parseTags`, `SensorsOutputParser` | `nodex-core-input` (tags), `nodex-core-output` (sensors) | only when one compared string (a tag piece in `parseTags`, a decoded JSON chip or label in `SensorsOutputParser`; JSON escapes are decoded first) holds 32 or more UTF-16 units of control (except TAB, LF, VT, FF, CR, NEL), format, mark, default-ignorable or U+07FA, U+0640, U+180A, U+1CD3, U+FE73 scalars (`collationHeavy`; smallest crash seen about 174 units); a heavy tag text still reaches `parseTags` with those scalars removed, a heavy JSON skips only that parse | called | `crashes-smoke/nodex-core-input/{arm64-nul-parsetags-badfree,del-run-parsetags-badfree}`, `crashes-smoke/nodex-core-output/sensors-del-run-badfree` |
| `CommandStatusParser` body prefix oracle compared Characters; the marker can start inside a grapheme cluster (U+0600 + `_`), so the Character prefix check failed (oracle bug, no product impact, #22) | `nodex-core-output` | prefix compared on UTF-8 bytes | Character `hasPrefix` | `crashes-smoke/nodex-core-output/status-body-prepend-char{,-0602}` |

The campaign runs `SWIFT_BACKTRACE=enable=no` (the Swift crash
backtracer confuses ASan and buries the fatal error; the kit sets it for every build and worker).
