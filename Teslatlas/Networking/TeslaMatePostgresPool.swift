import Foundation
import PostgresNIO
import NIOCore
import NIOPosix
import Logging

final class TeslaMatePostgresPool {
    private let configuration: TeslaMateDBClient.DBConfiguration
    private let eventLoopGroup: EventLoopGroup

    init(configuration: TeslaMateDBClient.DBConfiguration) {
        self.configuration = configuration
        self.eventLoopGroup = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    }

    deinit {
        try? eventLoopGroup.syncShutdownGracefully()
    }

    func withConnection<T>(_ action: @escaping (PostgresConnection) async throws -> T) async throws -> T {
        let logger = Logger(label: "com.teslatlas.postgres")
        let connection = try await PostgresConnection.connect(
            on: eventLoopGroup.next(),
            configuration: .init(
                host: configuration.host,
                port: configuration.port,
                username: configuration.user,
                password: configuration.password,
                database: configuration.databaseName,
                tls: .disable
            ),
            id: PostgresConnection.ID(),
            logger: logger
        ).get()

        do {
            let result = try await action(connection)
            try? await connection.close().get()
            return result
        } catch {
            try? await connection.close().get()
            throw error
        }
    }
}
