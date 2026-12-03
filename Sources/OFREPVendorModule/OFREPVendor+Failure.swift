extension OFREPVendor {
    /// Why a refresh got no evaluations from the server.
    public enum Failure: Error, Hashable, Sendable {
        /// The server refused the context (400), or JSON can't hold one of its attributes.
        case invalidContext
        /// The server refused the request's credentials (401 or 403).
        case unauthorized
        /// The server asked for fewer requests (429).
        case rateLimited
        /// The server failed to evaluate (a 5xx status, or one outside 100 through 599).
        case serverError
        /// The server answered with a status OFREP doesn't give, such as 404 for a URL that
        /// isn't an OFREP server's.
        case unexpectedStatus
        /// The server's body isn't a bulk evaluation: not JSON, no `flags` array, or an entry
        /// with neither a value nor an error code.
        case malformedResponse
        /// No response came back, such as when the host can't be reached.
        case unreachable
    }
}
