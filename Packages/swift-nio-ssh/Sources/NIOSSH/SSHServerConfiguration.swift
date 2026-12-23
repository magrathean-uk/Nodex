//===----------------------------------------------------------------------===//
//
// This source file is part of the SwiftNIO open source project
//
// Copyright (c) 2020 Apple Inc. and the SwiftNIO project authors
// Licensed under Apache License v2.0
//
// See LICENSE.txt for license information
// See CONTRIBUTORS.txt for the list of SwiftNIO project authors
//
// SPDX-License-Identifier: Apache-2.0
//
//===----------------------------------------------------------------------===//
// Modified by MAGRATHEAN UK LTD for Nodex, 2026: added maxAuthAttempts and the validation of the maximum packet size.

/// Configuration for an SSH server.
public struct SSHServerConfiguration {
    /// The user authentication delegate to be used with this server.
    public var userAuthDelegate: NIOSSHServerUserAuthenticationDelegate
    
    /// The enabled TransportProtectionSchemes
    public var transportProtectionSchemes: [NIOSSHTransportProtection.Type] = SSHConnectionStateMachine.bundledTransportProtectionSchemes
    
    /// The enabled KeyExchangeAlgorithms
    public var keyExchangeAlgorithms: [NIOSSHKeyExchangeAlgorithmProtocol.Type] = SSHKeyExchangeStateMachine.bundledKeyExchangeImplementations

    /// The global request delegate to be used with this server.
    public var globalRequestDelegate: GlobalRequestDelegate

    /// The host keys for this server.
    public var hostKeys: [NIOSSHPrivateKey]

    /// The ssh banner to display to clients upon authentication
    public var banner: UserAuthBanner?
    
    /// The maximum channel data payload size this server will accept and advertise.
    /// Must be at least 32768 bytes and leave 1024 bytes for SSH framing and padding.
    public var maximumPacketSize: Int = Constants.defaultMaximumChannelPacketSize {
        didSet {
            precondition(self.maximumPacketSize >= Constants.minimumChannelPacketSize,
                         "maximumPacketSize must be at least 32768 bytes (RFC 4253 §6.1)")
            precondition(self.maximumPacketSize <= Int(Constants.maximumChannelPacketSize),
                         "maximumPacketSize must leave room for SSH framing and padding (RFC 4253 §6).")
        }
    }

    /// The maximum number of SSH_MSG_USERAUTH_REQUEST messages handled on one connection. The default is 1024.
    public var maxAuthAttempts: Int?

    public init(hostKeys: [NIOSSHPrivateKey], userAuthDelegate: NIOSSHServerUserAuthenticationDelegate, globalRequestDelegate: GlobalRequestDelegate? = nil, banner: UserAuthBanner? = nil) {
        self.hostKeys = hostKeys
        self.userAuthDelegate = userAuthDelegate
        self.globalRequestDelegate = globalRequestDelegate ?? DefaultGlobalRequestDelegate()
        self.banner = banner
    }

    public init(hostKeys: [NIOSSHPrivateKey], userAuthDelegate: NIOSSHServerUserAuthenticationDelegate, globalRequestDelegate: GlobalRequestDelegate? = nil) {
        self.init(hostKeys: hostKeys, userAuthDelegate: userAuthDelegate, globalRequestDelegate: globalRequestDelegate, banner: nil)
    }
}

// MARK: - UserAuthBanner

public extension SSHServerConfiguration {
    /**
     Server sends `UserAuthBanner` to client some time during authentication.
     Client is obligated to display this banner to the end user, unless explicitely told
     to ignore banners.
     */
    struct UserAuthBanner {
        /**
         The message to be displayed by client to end user during authentication.
         Note that control characters contained in message might be filtered by
         client in accordance with RFC 4252.
         */
        public var message: String

        /// Tag describing the language used for message. Must obey RFC 3066
        public var languageTag: String

        public init(message: String, languageTag: String) {
            self.message = message
            self.languageTag = languageTag
        }
    }
}
