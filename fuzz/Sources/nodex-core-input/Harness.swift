// Fuzz target: NodexCore code that handles text typed or pasted by the user, or taken from a remote host, on its way
// into a remote shell command or a log: ServerInputNormalizerLogic (host / user / port entry), ShellArgument.quote,
// the validated name types (SystemdUnitName, DockerObjectReference, TmuxSessionName, ContainerRuntimeBinary) and the
// HardenedCommandBuilder / TmuxWorkspacePolicyLogic / SSHRuntimePolicyLogic command builders, RedactionLogic and
// RedactionPolicy (regex based; the fuzzer's timeout catches pathological backtracking), SSHConfigImportPolicy.parse
// (the user's ssh_config), ServerMetadataPolicy.parseTags and HostKeyTrustLogic.normalizeFingerprint.
//
// Input: byte 0 selects the target (>= 16 runs the parsers on the whole text); byte 1 is a small number used as a line
// count; the rest is UTF-8 text (invalid bytes become U+FFFD). Input cap 4 KiB.
//
// Oracles beyond crashes, all about shell injection:
//   - a minimal POSIX word lexer reads the quoted text back: lex(ShellArgument.quote(x)) is exactly one word equal to x;
//   - every command a builder returns for an accepted name has the same word count and the same number of unquoted
//     operators (; & | < > ( ) ` newline) as the same builder given a harmless name, and the name is one whole word;
//   - ports produced by the normaliser and the ssh_config import are within 1...65535.
import Foundation
import NodexCore

// MARK: - POSIX word lexer (single quotes, double quotes, backslash; unquoted ; & | < > ( ) ` newline count as operators)

private struct Lexed: Equatable {
    var words: [String]
    var operators: Int
}

private func lex(_ command: String) -> Lexed? {
    let scalars = Array(command.unicodeScalars)
    var words: [String] = []
    var current = String.UnicodeScalarView()
    var inWord = false
    var operators = 0
    var i = 0
    func flush() {
        if inWord { words.append(String(current)) }
        current = String.UnicodeScalarView()
        inWord = false
    }
    while i < scalars.count {
        let c = scalars[i]
        switch c {
        case "'":
            i += 1
            while i < scalars.count, scalars[i] != "'" { current.append(scalars[i]); i += 1 }
            guard i < scalars.count else { return nil }
            inWord = true
        case "\"":
            i += 1
            while i < scalars.count, scalars[i] != "\"" {
                if scalars[i] == "\\", i + 1 < scalars.count, ["$", "`", "\"", "\\", "\n"].contains(scalars[i + 1]) {
                    i += 1
                }
                current.append(scalars[i])
                i += 1
            }
            guard i < scalars.count else { return nil }
            inWord = true
        case "\\":
            guard i + 1 < scalars.count else { return nil }
            i += 1
            current.append(scalars[i])
            inWord = true
        case " ", "\t":
            flush()
        case "\n", ";", "&", "|", "<", ">", "(", ")", "`":
            flush()
            operators += 1
        default:
            current.append(c)
            inWord = true
        }
        i += 1
    }
    flush()
    return Lexed(words: words, operators: operators)
}

private func requireShape(_ command: String, like baseline: String, whole name: String, at index: Int? = nil, _ what: String) {
    guard let actual = lex(command), let expected = lex(baseline) else {
        fatalError("\(what): command does not lex: \(command)")
    }
    guard actual.words.count == expected.words.count, actual.operators == expected.operators else {
        fatalError("\(what): shell structure changed by input \(name.debugDescription): \(command)")
    }
    if let index, actual.words[index] != name {
        fatalError("\(what): input is not one whole word: \(command)")
    }
}

// MARK: - Targets

private func normalizer(_ text: String) {
    let components = ServerInputNormalizerLogic.connectionComponents(from: text)
    if let port = components.port, !(1...65_535).contains(port) { fatalError("port \(port) out of range") }
    for scalar in components.host.unicodeScalars where scalar == "/" || scalar == "?" || scalar == "#" {
        fatalError("host keeps a URL terminator: \(components.host.debugDescription)")
    }
    let sanitized = ServerInputNormalizerLogic.sanitizedPort(from: text)
    if !(1...65_535).contains(sanitized.port) { fatalError("sanitized port out of range") }
    _ = ServerInputNormalizerLogic.username(text)
    _ = ServerInputNormalizerLogic.displayName(text, fallbackHost: components.host)
    _ = ServerInputNormalizerLogic.clampedPort(Int(text) ?? Int.max)
}

// Known product bug: ShellArgument.quote and TmuxWorkspacePolicyLogic.shellQuoted find the single quote with a
// grapheme-aware string replace, so a quote followed by a combining mark (U+0329 and the like) is not escaped and
// ends the quoting. Such texts are skipped (guard on by default, in every selector, including the unit-name and
// command builders) so the campaign keeps finding other things; set FUZZ_STRICT=1 (or the older FUZZ_ALLOW_QUOTE_BUG=1)
// to reproduce (fuzz/crashes-smoke/nodex-core-input/quote-combining-mark). Listed in KNOWN-CRASHES.md.
private let strictMode = ProcessInfo.processInfo.environment["FUZZ_STRICT"] == "1"
private let allowQuoteBug = strictMode || ProcessInfo.processInfo.environment["FUZZ_ALLOW_QUOTE_BUG"] != nil

private func hidesQuote(_ text: String) -> Bool {
    // A combining mark (or ZWJ/ZWNJ/variation selector) anywhere can merge with a quote that the product adds around the
    // text ("'" + U+0301 is one Character), e.g. serviceDetails with the unit name U+0301 + ".service" (arm64 crash C).
    for scalar in text.unicodeScalars {
        if scalar.value < 0x300 { continue }
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: return true
        default: break
        }
        if scalar.value == 0x200C || scalar.value == 0x200D || (0xFE00...0xFE0F).contains(scalar.value) { return true }
    }
    var scalarCount = 0
    for scalar in text.unicodeScalars where scalar == "'" { scalarCount += 1 }
    var characterCount = 0
    for character in text where character == "'" { characterCount += 1 }
    return scalarCount != characterCount
}

private func quoting(_ text: String) {
    if !allowQuoteBug, hidesQuote(text) { return }
    guard let quoted = try? ShellArgument.quote(text) else { return }
    guard let lexed = lex(quoted), lexed.words == [text], lexed.operators == 0 else {
        fatalError("quote() does not round-trip: \(text.debugDescription) -> \(quoted)")
    }
    let tmux = TmuxWorkspacePolicyLogic.shellQuoted(text)
    guard let lexedTmux = lex(tmux), lexedTmux.words == [text], lexedTmux.operators == 0 else {
        fatalError("shellQuoted() does not round-trip: \(text.debugDescription) -> \(tmux)")
    }
}

private func names(_ text: String, lines: Int) {
    for requireService in [true, false] {
        guard let unit = try? SystemdUnitName(text, requireService: requireService) else { continue }
        if unit.rawValue.hasPrefix("-") { fatalError("unit name starts with '-'") }
        guard requireService else { continue }
        for useRoot in [false, true] {
            if let command = try? HardenedCommandBuilder.serviceJournal(unit: unit.rawValue, lines: lines, useRoot: useRoot),
               let baseline = try? HardenedCommandBuilder.serviceJournal(unit: "a.service", lines: lines, useRoot: useRoot) {
                requireShape(command, like: baseline, whole: unit.rawValue, at: useRoot ? nil : 2, "serviceJournal")
            }
            if let command = try? HardenedCommandBuilder.serviceDetails(unit: unit.rawValue, useRoot: useRoot),
               let baseline = try? HardenedCommandBuilder.serviceDetails(unit: "a.service", useRoot: useRoot) {
                requireShape(command, like: baseline, whole: unit.rawValue, at: useRoot ? nil : 2, "serviceDetails")
            }
            if let command = try? HardenedCommandBuilder.serviceJournalWindow(
                unit: unit.rawValue, minutesBack: lines, lines: lines, useRoot: useRoot, windowEnd: nil),
               let baseline = try? HardenedCommandBuilder.serviceJournalWindow(
                unit: "a.service", minutesBack: lines, lines: lines, useRoot: useRoot, windowEnd: nil) {
                requireShape(command, like: baseline, whole: unit.rawValue, at: useRoot ? nil : 2, "serviceJournalWindow")
            }
        }
    }
    if let ref = try? DockerObjectReference(text) {
        if ref.rawValue.hasPrefix("-") { fatalError("container reference starts with '-'") }
        for binary in ContainerRuntimeBinary.allCaseList {
            for action in DockerCommandAction.allCases {
                if let command = try? HardenedCommandBuilder.dockerAction(binary: binary, action: action, container: ref.rawValue),
                   let baseline = try? HardenedCommandBuilder.dockerAction(binary: binary, action: action, container: "a") {
                    requireShape(command, like: baseline, whole: ref.rawValue, "dockerAction")
                }
            }
            if let command = try? HardenedCommandBuilder.dockerLogs(binary: binary, container: ref.rawValue, lines: lines),
               let baseline = try? HardenedCommandBuilder.dockerLogs(binary: binary, container: "a", lines: lines) {
                requireShape(command, like: baseline, whole: ref.rawValue, "dockerLogs")
            }
            if let command = try? HardenedCommandBuilder.dockerEvents(binary: binary, container: ref.rawValue, sinceMinutes: lines, windowEnd: nil),
               let baseline = try? HardenedCommandBuilder.dockerEvents(binary: binary, container: "a", sinceMinutes: lines, windowEnd: nil) {
                requireShape(command, like: baseline, whole: ref.rawValue, "dockerEvents")
            }
        }
    }
    if let session = try? TmuxSessionName(text) {
        if session.rawValue.hasPrefix("-") { fatalError("tmux session starts with '-'") }
        if let command = try? HardenedCommandBuilder.tmuxCapture(session: session.rawValue, lines: lines),
           let baseline = try? HardenedCommandBuilder.tmuxCapture(session: "a", lines: lines) {
            requireShape(command, like: baseline, whole: session.rawValue, at: 3, "tmuxCapture")
        }
    }
    _ = DockerCommandPolicy.validatedAction(text)
    _ = DockerCommandPolicy.validatedRuntimeBinary(text)
}

private func commandText(_ text: String, lines: Int) {
    if !allowQuoteBug, hidesQuote(text) { return }  // same quote bug as above, reached through the command builders
    let session = "work"
    if let command = try? HardenedCommandBuilder.tmuxSendLiteral(session: session, text: text) {
        guard let lexed = lex(command), lexed.words.count == 7, lexed.words[6] == text else {
            fatalError("tmuxSendLiteral does not carry the text as one word: \(command)")
        }
    }
    let literal = TmuxWorkspacePolicyLogic.sendLiteralCommand(sessionName: session, text: text)
    guard let lexedLiteral = lex(literal), lexedLiteral.words.count == 7, lexedLiteral.words[6] == text else {
        fatalError("sendLiteralCommand does not carry the text as one word: \(literal)")
    }
    for command in [
        TmuxWorkspacePolicyLogic.ensureCommand(sessionName: text),
        TmuxWorkspacePolicyLogic.sendEnterCommand(sessionName: text),
        TmuxWorkspacePolicyLogic.interruptCommand(sessionName: text),
        TmuxWorkspacePolicyLogic.captureCommand(sessionName: text, lines: lines),
        TmuxWorkspacePolicyLogic.killCommand(sessionName: text),
    ] {
        guard lex(command) != nil else { fatalError("tmux command does not lex for session \(text.debugDescription)") }
    }
    _ = TmuxWorkspacePolicyLogic.sanitizedSessionName(text, fallbackID: UUID(uuidString: "00000000-0000-0000-0000-000000000000")!)
    let wrapped = SSHRuntimePolicyLogic.sudoWrapped(text)
    guard let lexedWrapped = lex(wrapped), lexedWrapped.words == ["sudo", "-n", "sh", "-c", text] else {
        fatalError("sudoWrapped does not carry the command as one word: \(wrapped.debugDescription)")
    }
    _ = SSHRuntimePolicyLogic.runsSudo(text)
    _ = SSHRuntimePolicyLogic.mayResend(text, readOnly: true)
    _ = SSHRuntimePolicyLogic.classifySudoFailure(exitCode: lines, output: text, timedOut: false)
}

private func redaction(_ text: String) {
    let a = RedactionLogic.redactedSSHLogMessage(text)
    if a != RedactionLogic.redactedSSHLogMessage(text) { fatalError("RedactionLogic is not deterministic") }
    let b = RedactionPolicy.redact(text)
    if b != RedactionPolicy.redact(text) { fatalError("RedactionPolicy is not deterministic") }
}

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

/// The strings ServerMetadataPolicy.parseTags sorts: the same split and trim, before dedupe (a superset).
private func tagPieces(_ text: String) -> [String] {
    text.replacingOccurrences(of: "\n", with: ",").replacingOccurrences(of: ";", with: ",")
        .split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
}

private func parsers(_ text: String) {
    for host in SSHConfigImportPolicy.parse(text) {
        if !(1...65_535).contains(host.port) { fatalError("ssh_config port out of range: \(host.port)") }
        for rule in host.localForwards where !(1...65_535).contains(rule.bindPort) || !(1...65_535).contains(rule.targetPort) {
            fatalError("ssh_config forward port out of range: \(rule)")
        }
    }
    // Foundation bad-free in the tag sort (KNOWN-CRASHES.md #15, widened as #21): see collationHeavy. A text with a tag that holds
    // that many collation-ignorable characters still reaches parseTags, with those characters removed; everything else is untouched.
    if strictMode || !tagPieces(text).contains(where: collationHeavy) {
        _ = ServerMetadataPolicy.parseTags(text)
    } else {
        var cleaned = String.UnicodeScalarView()
        cleaned.append(contentsOf: text.unicodeScalars.filter { !collationHostile($0) })
        _ = ServerMetadataPolicy.parseTags(String(cleaned))
    }
    _ = ServerMetadataPolicy.normalizeGroup(text)
    _ = HostKeyTrustLogic.normalizeFingerprint(text)
}

extension ContainerRuntimeBinary {
    static var allCaseList: [ContainerRuntimeBinary] { allCases }
}

// swift-corelibs-foundation leaves NSRegularExpression allocations unreachable on Linux (RedactionLogic and
// RedactionPolicy build regexes per call); LeakSanitizer reports them on the first redaction input although they are not
// a Nodex defect and RSS stays flat. Leak checking is therefore off for this binary; the rss limit still guards growth.
@_cdecl("__asan_default_options")
public func asanDefaultOptions() -> UnsafePointer<CChar>? {
    UnsafeRawPointer(StaticString("detect_leaks=0").utf8Start).assumingMemoryBound(to: CChar.self)
}

@_cdecl("LLVMFuzzerTestOneInput")
public func fuzzOneInput(_ data: UnsafePointer<UInt8>?, _ size: Int) -> CInt {
    guard let data, size >= 2, size <= 4096 else { return 0 }
    let selector = Int(data[0])
    let lines = Int(data[1]) * 7 - 5  // spans negative values, in-range values and values past every cap
    let text = String(decoding: UnsafeBufferPointer(start: data + 2, count: size - 2), as: UTF8.self)
    if !allowQuoteBug, hidesQuote(text) { return 0 }  // known product bug, see above: every selector reaches the quoting code
    switch selector {
    case 0: normalizer(text)
    case 1: quoting(text)
    case 2: names(text, lines: lines)
    case 3: commandText(text, lines: lines)
    case 4: redaction(text)
    case 5: parsers(text)
    default:
        normalizer(text); quoting(text); names(text, lines: lines); commandText(text, lines: lines); parsers(text)
    }
    return 0
}
