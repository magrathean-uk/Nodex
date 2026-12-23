// Fuzz target: NodexCore parsers of remote output (Packages/NodexCore). Pure Swift, built as the package itself.
// Covered: SectionedOutputParser, DockerOutputParser (ps, stats, sizes), SensorsOutputParser (JSON and text),
// CapabilityProbeParser, SystemdServiceDetailsPolicy, StorageHealthPolicy, SecurityUpdatePolicy, AutoDiscoveryPolicy,
// UptimeCheckPolicy, PrometheusTextParser, GlancesJSONParser, NetdataJSONParser, CommandStatusParser, NetworkStreamFrameParser,
// IncrementalUTF8Decoder, BoundedOutputBuffer.
//
// Input: byte 0 selects the parser (>= 32 runs every text parser on the whole input); the rest is UTF-8 text (invalid
// bytes become U+FFFD). Stateful targets (frame parser, UTF-8 decoder, bounded buffer) take byte 1 as a chunk size and
// the text after it. Input cap 8 KiB.
// Oracles beyond crashes: section keys are uppercase tokens; parsers are deterministic; parsed sizes are not
// negative; the exit status of CommandStatusParser is 0...255 or -1; chunking independence for the frame parser (when
// its buffer cap is not hit), the UTF-8 decoder (valid input) and the bounded buffer (stored bytes never exceed the
// cap, truncation flag matches the total).
import Foundation
import NodexCore

// Foundation on Linux (swift 6.4.3, x86 and arm64): String.localizedCaseInsensitiveCompare and localizedStandardCompare free a
// stack buffer ("attempting free on address which was not malloc()-ed" in _CFCompareStringsWithLocale) when one of the compared
// strings holds a long run of collation-ignorable characters (KNOWN-CRASHES.md #15, widened as #21). Not just NUL/BEL: DEL (U+007F)
// does it. A scan of U+0000...U+1FFFF and U+E0000... (jobs/nodex-triage, one run per scalar) found 302 trigger scalars: C0/C1
// controls except TAB, LF, VT, FF, CR and NEL; format characters (Cf); many combining marks (Mn, Me); U+034F; U+07FA, U+0640,
// U+180A, U+1CD3, U+FE73. collationHostile(scalar) is a superset of those. The product runs on Apple Foundation (iOS): not affected.
// The crash needs a lot of them in ONE compared string (jobs/nodex-fix: nothing below 118+56 DEL, or 88 scalars of U+1D167 = 176
// UTF-16 units, crashes; a single mark, an emoji VS16/ZWJ, a BOM or an ESC never does), so the guard counts UTF-16 units of hostile
// scalars per compared string and acts only at collationUnitLimit (32, far below the minimum seen). It looks at the strings the
// product really compares (decoded), not at the raw text, so JSON \u escapes cannot bypass it. Off under FUZZ_STRICT=1.
private let collationUnitLimit = 32

private func collationHostile(_ scalar: Unicode.Scalar) -> Bool {
    let v = scalar.value
    if v >= 0x20 && v < 0x7F { return false }
    if (0x09...0x0D).contains(v) || v == 0x85 { return false }
    switch scalar.properties.generalCategory {
    case .control, .format, .nonspacingMark, .spacingMark, .enclosingMark, .surrogate: return true
    default: break
    }
    return scalar.properties.isDefaultIgnorableCodePoint || [0x07FA, 0x0640, 0x180A, 0x1CD3, 0xFE73].contains(v)
}

private func collationHeavy(_ string: String) -> Bool {
    var units = 0
    for scalar in string.unicodeScalars where collationHostile(scalar) {
        units += scalar.utf16.count
        if units >= collationUnitLimit { return true }
    }
    return false
}

/// True when SensorsOutputParser's JSON path would sort a decoded chip name or label (the only localizedStandardCompare callers)
/// that holds that many collation-ignorable characters. Mirrors parseJSON's decode. The plain-text path has no locale compare.
private func sensorsCompareHostile(_ text: String) -> Bool {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8),
        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    else { return false }
    for (chip, value) in root {
        if collationHeavy(chip) { return true }
        if let features = value as? [String: Any], features.keys.contains(where: collationHeavy) { return true }
    }
    return false
}
private let strictMode = ProcessInfo.processInfo.environment["FUZZ_STRICT"] == "1"

private func chunks(_ bytes: [UInt8], size: Int) -> [[UInt8]] {
    let n = max(1, size)
    return stride(from: 0, to: bytes.count, by: n).map { Array(bytes[$0..<min(bytes.count, $0 + n)]) }
}

private func textParsers(_ index: Int, _ text: String) {
    switch index {
    case 0:
        let sections = SectionedOutputParser.split(text)
        if sections != SectionedOutputParser.split(text) { fatalError("split is not deterministic") }
        for key in sections.keys where !SectionedOutputParser.isSectionHeader(Substring("[\(key)]")) {
            fatalError("section key is not a header token: \(key)")
        }
    case 1: _ = DockerOutputParser.containers(raw: text)
    case 2: _ = DockerOutputParser.stats(raw: text)
    case 3: if let size = DockerOutputParser.bytes(fromSize: text), size < 0 { fatalError("negative docker size") }
    case 4: if strictMode || !sensorsCompareHostile(text) { _ = SensorsOutputParser.parse(text) }
    case 5: _ = CapabilityProbeParser.parse(text)
    case 6: _ = SystemdServiceDetailsPolicy.parse(text)
    case 7: _ = StorageHealthPolicy.parse(text)
    case 8: _ = SecurityUpdatePolicy.parse(text)
    case 9: _ = AutoDiscoveryPolicy.discover(from: text)
    case 10: _ = UptimeCheckPolicy.parse(text)
    case 11: _ = PrometheusTextParser.parse(text)
    case 12:
        _ = GlancesJSONParser.parse(text)
        _ = NetdataJSONParser.parse(text, chart: "system.cpu")
    default: break
    }
}

@_cdecl("LLVMFuzzerTestOneInput")
public func fuzzOneInput(_ data: UnsafePointer<UInt8>?, _ size: Int) -> CInt {
    guard let data, size >= 1, size <= 8192 else { return 0 }
    let bytes = Array(UnsafeBufferPointer(start: data, count: size))
    let selector = Int(bytes[0])
    let body = Array(bytes.dropFirst())
    let text = String(decoding: body, as: UTF8.self)

    switch selector {
    case 13:
        // CommandStatusParser: argument 0 = id, argument 1 = output (split at 0x1E).
        let pieces = text.split(separator: "\u{1E}", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let id = pieces.first ?? ""
        let output = pieces.count > 1 ? pieces[1] : ""
        for prefix in ["__NODEX_STATUS__", ""] {
            if let result = CommandStatusParser(markerPrefix: prefix).parse(output: output, id: id) {
                guard (0...255).contains(result.exitCode) || result.exitCode == -1 else { fatalError("exit code \(result.exitCode)") }
                // Compare bytes, not Characters: Foundation's range(of:) matches by UTF-16 unit, so the marker can start inside a grapheme
                // cluster (U+0600 + "_" is one Character) and the body then ends mid-cluster. That is harmless (KNOWN-CRASHES.md #22, oracle bug).
                guard strictMode ? output.hasPrefix(result.body) : output.utf8.starts(with: result.body.utf8) else { fatalError("status body is not a prefix of the output") }
            }
        }
    case 14:
        // NetworkStreamFrameParser: byte 1 chunk size, byte 2 marker length (1...8), then marker, then stream.
        guard body.count >= 3 else { return 0 }
        let chunkSize = Int(body[0]) % 40 + 1
        let markerLength = Int(body[1]) % 8 + 1
        guard body.count >= 2 + markerLength else { return 0 }
        let marker = String(decoding: body[2..<(2 + markerLength)], as: UTF8.self)
        let stream = Array(body[(2 + markerLength)...])
        guard !marker.isEmpty else { return 0 }
        var whole = NetworkStreamFrameParser(marker: marker, maxBufferedBytes: 1 << 20)
        let wholeFrames = whole.append(Data(stream))
        var piecewise = NetworkStreamFrameParser(marker: marker, maxBufferedBytes: 1 << 20)
        var pieceFrames: [String] = []
        for piece in chunks(stream, size: chunkSize) { pieceFrames += piecewise.append(Data(piece)) }
        // Frames are decoded per frame; a multi-byte character cut by the marker cannot differ because the marker
        // is searched on bytes in both runs. Compare only when the marker text is a whole number of bytes (always).
        if wholeFrames != pieceFrames { fatalError("frame parser depends on chunking: \(wholeFrames) vs \(pieceFrames)") }
        if whole.bufferedByteCount != piecewise.bufferedByteCount { fatalError("buffered byte count depends on chunking") }
        // Small cap: must stay bounded.
        var capped = NetworkStreamFrameParser(marker: marker, maxBufferedBytes: 64)
        for piece in chunks(stream, size: chunkSize) { _ = capped.append(Data(piece)) }
        if capped.bufferedByteCount > 64 + 0 { fatalError("frame parser buffer exceeds its cap: \(capped.bufferedByteCount)") }
    case 15:
        // IncrementalUTF8Decoder: byte 1 chunk size, then bytes.
        guard let first = body.first else { return 0 }
        let stream = Array(body.dropFirst())
        var decoder = IncrementalUTF8Decoder()
        var out = ""
        for piece in chunks(stream, size: Int(first) % 7 + 1) { out += decoder.decode(piece) }
        if let valid = String(bytes: stream, encoding: .utf8), out != valid {
            fatalError("incremental UTF-8 decode differs from whole decode")
        }
    case 16:
        // BoundedOutputBuffer: byte 1 cap (0...255), byte 2 chunk size, then bytes.
        guard body.count >= 2 else { return 0 }
        let cap = Int(body[0])
        let stream = Array(body.dropFirst(2))
        var buffer = BoundedOutputBuffer(maxBytes: cap)
        for piece in chunks(stream, size: Int(body[1]) % 17 + 1) { buffer.append(piece) }
        let result = buffer.result()
        if result.byteCount > cap { fatalError("buffer holds \(result.byteCount) bytes, cap \(cap)") }
        if result.wasTruncated != (stream.count > cap) { fatalError("truncation flag does not match the input size") }
        if result.byteCount != min(cap, stream.count) { fatalError("stored byte count is wrong") }
    case 32...:
        for index in 0...12 { textParsers(index, text) }
    default:
        textParsers(selector, text)
    }
    return 0
}
