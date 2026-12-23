import Foundation

/// The simulated server of demo mode. It exists only in the app, so no request for it may reach the network. It is
/// told by its host name: a real server can carry the demo server's ID, because older versions let it be edited.
public enum DemoServer {
    public static let hostname = "demo.nodex.app"
    public static let refusal = "The demo server is simulated, so nothing was sent."
}
