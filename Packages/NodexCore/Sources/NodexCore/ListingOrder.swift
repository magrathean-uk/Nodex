/// Orders the answers of overlapping requests for one list by when each was asked, not by when it came back. A start-up
/// listing and an ordinary refresh run on two channels, so the earlier one can answer last.
public struct ListingOrder: Equatable, Sendable {
    /// Which request an answer belongs to. A later request has the higher number.
    public typealias Request = Int

    private var lastRequest: Request = 0
    private var newestAnswer: Request = 0
    private var newestListing: Request = 0

    public init() {}

    /// Call when the request is sent.
    public mutating func begin() -> Request {
        lastRequest += 1
        return lastRequest
    }

    /// Call when the list is cleared because its connection ended. No request made before may show its answer then.
    public mutating func forgetRequests() {
        newestAnswer = lastRequest
        newestListing = lastRequest
    }

    /// Whether the answer to `request` may be shown, which also records it as shown. A listing never replaces a newer
    /// listing. A failure replaces no newer answer at all: an older attempt that failed says nothing about a server
    /// that has answered since. An older listing may still follow a newer failure, because rows are better than none.
    public mutating func accepts(_ request: Request, isListing: Bool) -> Bool {
        guard request > (isListing ? newestListing : newestAnswer) else { return false }
        newestAnswer = max(newestAnswer, request)
        if isListing { newestListing = request }
        return true
    }
}
