//
//  SSHDiagnostic.swift
//  Nodex
//

import Foundation
import NIOCore
import NIOPosix
import NodexCore
@preconcurrency import NIOSSH

/// The server's RSA host key is shorter or longer than the app can check.
struct UnsupportedHostKeySize: Error {
    let bytes: Int
}

// MARK: - SSHDiagnostic

struct SSHDiagnostic: Sendable {
    let title: String
    let summary: String       // short one-liner
    let detail: String        // longer explanation
    let suggestion: String    // what to try
    let rawMessage: String    // technical detail for copy-paste

    init(title: String, summary: String, detail: String = "", suggestion: String, rawMessage: String = "") {
        self.title = title
        self.summary = summary
        self.detail = redactedSSHLogMessage(detail.isEmpty ? summary : detail)
        self.suggestion = suggestion
        self.rawMessage = redactedSSHLogMessage(rawMessage)
    }

    /// Translate any SSH-related error into a structured diagnostic.
    static func from(_ error: Error) -> SSHDiagnostic {
        if let e = error as? SSHError {
            return fromSSHError(e)
        }
        if let e = error as? NIOSSHError {
            return fromNIOSSH(e)
        }
        if let e = error as? UnsupportedHostKeySize {
            return .init(
                title: "Host Key Size Not Supported",
                summary: "The server's RSA host key is too \(e.bytes < 256 ? "short" : "long").",
                detail: "The server's RSA host key has about \(e.bytes * 8) bits. Nodex can check RSA host keys of 2048 to 8192 bits.",
                suggestion: "Give the server an Ed25519 host key, or an RSA one of 3072 or 4096 bits. If \(SettingsPlace.knownHosts) lists the old RSA key for this server, remove that entry afterwards and compare the new fingerprint when Nodex shows it.",
                rawMessage: "unsupportedHostKeySize bytes=\(e.bytes)"
            )
        }
        if let e = error as? ChannelError {
            return fromChannel(e)
        }
        if let e = error as? IOError {
            return fromPOSIX(NSError(domain: NSPOSIXErrorDomain, code: Int(e.errnoCode)))
        }
        if let e = error as? NIOConnectionError {
            return from(connectCause(e))
        }
        let nsError = error as NSError
        if nsError.domain == NSPOSIXErrorDomain {
            return fromPOSIX(nsError)
        }
        return .init(
            title: "Connection Error",
            summary: "An unexpected error occurred.",
            detail: error.localizedDescription,
            suggestion: "Check your server address and credentials, then try again.",
            rawMessage: error.localizedDescription
        )
    }

    /// NIO wraps the failure of each address it tried in one opaque error; the user needs the socket's own.
    /// A refusal comes first: only it shows that the host answered.
    private static func connectCause(_ failed: NIOConnectionError) -> Error {
        let causes = failed.connectionErrors.map(\.error)
        return causes.first { ($0 as? IOError)?.errnoCode == ECONNREFUSED } ?? causes.first
            ?? SSHError.connectionFailed("The server name could not be looked up.")
    }

    /// User-facing error string combining summary + suggestion.
    var userMessage: String {
        suggestion.isEmpty ? summary : "\(summary) \(suggestion)"
    }

    // MARK: - Nodex SSHError

    private static func fromSSHError(_ e: SSHError) -> SSHDiagnostic {
        switch e {
        case .connectionFailed(let msg):
            let lower = msg.lowercased()
            if lower.contains("refused") {
                return .init(
                    title: "Connection Refused",
                    summary: "The server refused the connection.",
                    detail: msg,
                    suggestion: "Verify the port. Check that sshd is running: sudo systemctl status ssh",
                    rawMessage: msg
                )
            }
            if lower.contains("timed out") || lower.contains("timeout") {
                return .init(
                    title: "Connection Timed Out",
                    summary: "No response from the server.",
                    detail: msg,
                    suggestion: "Check hostname/IP and port. Ensure the SSH port is open in the firewall.",
                    rawMessage: msg
                )
            }
            if lower.contains("unreachable") || lower.contains("network") {
                return .init(
                    title: "Host Unreachable",
                    summary: "Cannot reach the server.",
                    detail: msg,
                    suggestion: "Check your internet/VPN connection. Verify the server IP address.",
                    rawMessage: msg
                )
            }
            if lower.contains("password not found") || lower.contains("key not found") {
                return .init(
                    title: "Missing Credentials",
                    summary: "Saved credentials not found.",
                    detail: msg,
                    suggestion: "Edit the server and re-enter your credentials.",
                    rawMessage: msg
                )
            }
            return .init(
                title: "Connection Failed",
                summary: msg,
                // A message from SSHConnectionErrorMapper ends with its own advice, after a dash.
                suggestion: msg.contains(" — ") ? "" : "Check your server settings and try again.",
                rawMessage: msg
            )
        case .authenticationFailed(let msg):
            return .init(
                title: "Authentication Failed",
                summary: msg,
                detail: "The server rejected your credentials.",
                suggestion: "Check your username and password or ensure your public key is in ~/.ssh/authorized_keys on the server.",
                rawMessage: msg
            )
        case .timeout:
            return .init(
                title: "Operation Timed Out",
                summary: "The SSH operation timed out.",
                detail: "The connection or command took longer than the allowed timeout. This can happen on high-latency networks or VPN connections.",
                suggestion: "Try again. If using a VPN (e.g. WireGuard), ensure the tunnel is connected and the server is reachable.",
                rawMessage: "SSHError.timeout"
            )
        case .commandFailed(let msg):
            return .init(
                title: "Command Failed",
                summary: "A remote command failed.",
                detail: msg,
                suggestion: "Check the server logs or try running the command manually via SSH.",
                rawMessage: msg
            )
        case .hostKeyMismatch(let host, let old, let new):
            return .init(
                title: "⚠️ Host Key Changed",
                summary: "The server's identity has changed.",
                detail: "The host key for \(host) no longer matches the trusted key.\nOld: \(old)\nNew: \(new)\nThis may indicate a server rebuild or a man-in-the-middle attack.",
                suggestion: "If you rebuilt the server, go to \(SettingsPlace.knownHosts) and remove the old entry, then reconnect.",
                rawMessage: "hostKeyMismatch host=\(host)"
            )
        case .hostKeyNotTrusted(let host):
            return .init(
                title: "Host Not Trusted",
                summary: "Connection refused — host key not accepted.",
                detail: "The host key for \(host) was not accepted on this device.",
                suggestion: "Tap the server again and approve the host key when prompted.",
                rawMessage: "hostKeyNotTrusted host=\(host)"
            )
        case .hostKeyStoreFailed(let msg):
            return .init(
                title: "Saved Host Keys Unavailable",
                summary: msg,
                suggestion: "",
                rawMessage: "hostKeyStoreFailed"
            )
        case .parseError(let msg):
            return .init(
                title: "Parse Error",
                summary: "Could not read the server response.",
                detail: msg,
                suggestion: "This may be a compatibility issue with your Linux distribution. Please report it: Contact Support is on the connection test and in Settings, About.",
                rawMessage: msg
            )
        case .notImplemented:
            return .init(
                title: "Not Available",
                summary: "SSH is not available.",
                suggestion: "Contact support.",
                rawMessage: "SSHError.notImplemented"
            )
        }
    }

    // MARK: - NIOSSHError
    // NIOSSHError.ErrorType is a struct (not an enum), so we use equality comparisons.

    private static func fromNIOSSH(_ e: NIOSSHError) -> SSHDiagnostic {
        let desc = String(describing: e)
        let t = e.type
        if t == .keyExchangeNegotiationFailure || t == .unknownPacketType {
            return .init(
                title: "Algorithm Mismatch",
                summary: "No common cipher or key exchange algorithm.",
                detail: "The server and app could not agree on a shared encryption algorithm.",
                suggestion: "Ensure your server's sshd_config supports modern algorithms (e.g. mlkem768x25519-sha256 or curve25519-sha256, and aes256-gcm, or aes256-ctr with an encrypt-then-MAC (-etm) MAC).",
                rawMessage: desc
            )
        }
        if t == .invalidSSHMessage || t == .protocolViolation || t == .invalidPacketFormat {
            return .init(
                title: "Protocol Violation",
                summary: "The server sent an unexpected message.",
                detail: "Received unexpected data. You may be connecting to the wrong port or service.",
                suggestion: "Confirm you are connecting to an SSH service on the correct port, not HTTP or another protocol.",
                rawMessage: desc
            )
        }
        if t == .insufficientPadding || t == .excessPadding || t == .weakSharedSecret {
            return .init(
                title: "Weak Key Exchange",
                summary: "Key exchange produced a weak shared secret.",
                detail: "The server may have a weak DH configuration.",
                suggestion: "Ask your server admin to add 'KexAlgorithms curve25519-sha256' to sshd_config.",
                rawMessage: desc
            )
        }
        if t == .invalidExchangeHashSignature || t == .invalidUserAuthSignature {
            return .init(
                title: "Handshake Failed",
                summary: "Invalid exchange hash signature.",
                suggestion: "Verify the server's host key is trusted. Remove the old entry in \(SettingsPlace.knownHosts) and reconnect.",
                rawMessage: desc
            )
        }
        if t == .channelSetupRejected {
            return .init(
                title: "Session Rejected",
                summary: "The server rejected the session channel.",
                suggestion: "Verify the user account has shell access. Check AllowUsers/DenyUsers in sshd_config.",
                rawMessage: desc
            )
        }
        if t == .tcpShutdown {
            return .init(
                title: "Connection Closed",
                summary: "The server closed the connection.",
                suggestion: "Try reconnecting. Check the SSH service's log on the server for clues.",
                rawMessage: desc
            )
        }
        return .init(
            title: "SSH Protocol Error",
            summary: "An SSH protocol error occurred.",
            detail: desc,
            suggestion: "Check the server is reachable and running a compatible SSH version.",
            rawMessage: desc
        )
    }

    // MARK: - ChannelError

    private static func fromChannel(_ e: ChannelError) -> SSHDiagnostic {
        switch e {
        case .connectTimeout:
            return .init(
                title: "Connection Timed Out",
                summary: "Could not reach the server in time.",
                detail: "The TCP connection timed out before the server responded.",
                suggestion: "Verify the hostname and port. Check that the SSH port is open in the firewall. If using a VPN, ensure it's connected.",
                rawMessage: "ChannelError.connectTimeout"
            )
        case .eof:
            return .init(
                title: "Connection Closed",
                summary: "The server closed the connection.",
                suggestion: "Try reconnecting. Check the SSH service's log on the server for clues.",
                rawMessage: "ChannelError.eof"
            )
        case .ioOnClosedChannel, .alreadyClosed:
            return .init(
                title: "Channel Closed",
                summary: "I/O attempted on a closed channel.",
                suggestion: "Reconnect to the server.",
                rawMessage: "ChannelError.closed"
            )
        case .outputClosed:
            return .init(
                title: "Output Closed",
                summary: "The connection output was closed.",
                suggestion: "Reconnect to the server.",
                rawMessage: "ChannelError.outputClosed"
            )
        case .inputClosed:
            return .init(
                title: "Input Closed",
                summary: "The connection input was closed.",
                suggestion: "Reconnect to the server.",
                rawMessage: "ChannelError.inputClosed"
            )
        default:
            return .init(
                title: "Network Error",
                summary: "A network channel error occurred.",
                detail: String(describing: e),
                suggestion: "Check your network connection and try again.",
                rawMessage: String(describing: e)
            )
        }
    }

    // MARK: - POSIX

    private static func fromPOSIX(_ e: NSError) -> SSHDiagnostic {
        switch Int32(e.code) {
        case ECONNREFUSED:
            return .init(
                title: "Connection Refused",
                summary: "The server refused the connection.",
                detail: "The TCP connection was actively refused. The host is reachable but nothing is listening on that port.",
                suggestion: "Verify the port number. Check sshd is running: sudo systemctl status ssh",
                rawMessage: "POSIX ECONNREFUSED (\(e.code))"
            )
        case ETIMEDOUT:
            return .init(
                title: "Connection Timed Out",
                summary: "No response from the server.",
                detail: "The connection timed out. The server may be offline, unreachable, or a firewall is silently dropping packets.",
                suggestion: "Check hostname/IP and port. Ensure the SSH port is open in the server firewall. If using WireGuard/VPN, verify the tunnel is up.",
                rawMessage: "POSIX ETIMEDOUT (\(e.code))"
            )
        case ENETUNREACH, EHOSTUNREACH:
            return .init(
                title: "Host Unreachable",
                summary: "Cannot reach the server.",
                detail: "No network route to the server. You may be offline, on the wrong network, or the server IP may have changed.",
                suggestion: "Check your internet connection. If using a private IP (e.g. 10.x.x.x), ensure you are on the same network or VPN.",
                rawMessage: "POSIX ENETUNREACH/EHOSTUNREACH (\(e.code))"
            )
        case ECONNRESET:
            return .init(
                title: "Connection Reset",
                summary: "The server reset the connection.",
                detail: "The server forcibly closed the connection (TCP RST). sshd may have crashed, the server rebooted, or a firewall rule terminated the session.",
                suggestion: "Check the server is still running. If using fail2ban, verify your IP is not blocked.",
                rawMessage: "POSIX ECONNRESET (\(e.code))"
            )
        case ENOTCONN:
            return .init(
                title: "Not Connected",
                summary: "No active connection.",
                suggestion: "Reconnect to the server.",
                rawMessage: "POSIX ENOTCONN (\(e.code))"
            )
        default:
            return .init(
                title: "Network Error",
                summary: "A system network error occurred.",
                detail: e.localizedDescription,
                suggestion: "Check your network connection and server availability.",
                rawMessage: "POSIX \(e.code): \(e.localizedDescription)"
            )
        }
    }
}
