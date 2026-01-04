import Foundation
import Network

enum LocalNetworkAccessRequester {
    enum Status {
        case idle
        case requesting
        case granted
        case denied
    }

    private static var status: Status = .idle
    private static var hasRequested = false
    private static var browser: NWBrowser?

    static func requestAccessIfNeeded() {
        guard !hasRequested else { return }
        hasRequested = true
        requestAccess()
    }

    static func requestAccess() {
        guard status != .requesting else { return }
        status = .requesting

        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true

        let browser = NWBrowser(for: .bonjour(type: "_postgresql._tcp", domain: nil), using: parameters)
        browser.stateUpdateHandler = { state in
            DispatchQueue.main.async {
                handleState(state)
            }
        }

        Self.browser = browser
        browser.start(queue: .main)
    }

    private static func handleState(_ state: NWBrowser.State) {
        switch state {
        case .ready:
            finish(granted: true)
        case .failed:
            finish(granted: false)
        case .cancelled:
            if status == .requesting {
                status = .denied
            }
        default:
            break
        }
    }

    private static func finish(granted: Bool) {
        status = granted ? .granted : .denied
        browser?.cancel()
        browser = nil
    }
}
