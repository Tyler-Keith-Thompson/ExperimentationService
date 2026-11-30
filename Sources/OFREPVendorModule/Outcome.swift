import Foundation
import HTTPTypes
import RESTService

/// What a request came to.
enum Outcome: Sendable {
    /// New evaluations, and their entity tag when the server gave one.
    case evaluated([String: Evaluation], eTag: EntityTag?)
    /// A 304: the evaluations held are still current.
    case notModified
    /// No evaluations, and how long the server asked to wait before the next request.
    case failed(OFREPVendor.Failure, retryAfter: Duration?)

    /// The outcome of a response RESTService gave rather than threw: a status below 400.
    init(data: Data, response: HTTPResponse) {
        switch response.status.code {
        case 304:
            self = .notModified
        case 200 ..< 300:
            do {
                let body = try BulkEvaluationResponse.decoded(from: data)
                // An entity tag that breaks the grammar is no validator to send back, so the
                // next request asks unconditionally.
                self = .evaluated(body.evaluations, eTag: try? response.headerFields.value(EntityTag.self))
            } catch {
                self = .failed(error, retryAfter: nil)
            }
        default:
            self = .failed(.unexpectedStatus, retryAfter: nil)
        }
    }

    /// The outcome of a request that ended in `error`: RESTService's error for a 4xx or 5xx
    /// status, or for a request that got no response.
    init(_ error: any Error) {
        // No cancellation case: Afluent's `catch` rethrows CancellationError without asking, and
        // each operator checks for cancellation before and after it runs, so a cancelled refresh
        // never reaches the step that records an outcome.
        switch error {
        case let failure as OFREPVendor.Failure:
            self = .failed(failure, retryAfter: nil)
        case let clientError as HTTPClientError:
            switch clientError.status.code {
            case 400: self = .failed(.invalidContext, retryAfter: nil)
            case 401, 403: self = .failed(.unauthorized, retryAfter: nil)
            case 429: self = .failed(.rateLimited, retryAfter: Self.wait(requestedBy: clientError.response))
            default: self = .failed(.unexpectedStatus, retryAfter: nil)
            }
        case let serverError as HTTPServerError:
            self = .failed(.serverError, retryAfter: Self.wait(requestedBy: serverError.response))
        default:
            self = .failed(.unreachable, retryAfter: nil)
        }
    }

    // The wall clock's now rather than the injected clock's: a Retry-After date is a calendar
    // date, read against the time the response arrived. A field that breaks the grammar asks for
    // no wait, so the polling interval applies.
    private static func wait(requestedBy response: HTTPResponse?) -> Duration? {
        let receivedAt = Date()
        guard let retryAfter = try? response?.retryAfter(receivedAt: receivedAt) else {
            return nil
        }
        return retryAfter.delay(after: receivedAt)
    }
}
