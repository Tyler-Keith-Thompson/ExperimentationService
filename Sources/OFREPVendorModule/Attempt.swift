import Clocks
import FeatureFlags
import HTTPTypes
import RESTService

/// One request an ``OFREPVendor`` sends: its number, what it asks and when it went.
struct Attempt: Sendable {
    var number: UInt64
    var context: EvaluationContext
    /// The entity tag of the evaluations the vendor holds, sent as `If-None-Match`.
    var eTag: EntityTag?
    var sentAt: AnyClock<Duration>.Instant

    /// `request` as a bulk evaluation sends it: carrying `headerFields`, its body JSON, asking for
    /// JSON, and conditional on the entity tag held.
    func prepared(_ request: HTTPRequest, carrying headerFields: HTTPFields) -> HTTPRequest {
        // The vendor's fields go on here rather than as the configuration's defaults, which
        // RESTService sends only to its base URL's origin, as every vendor shares one
        // configuration. Adding them unscoped is safe only because the request goes to the
        // vendor's `endpoint`, always `baseURL.appending(path:)` and so the base URL's origin.
        var request = request
        request.headerFields.append(contentsOf: headerFields)
        request.headerFields[.contentType] = "application/json"
        request.headerFields[.accept] = "application/json"
        if let eTag {
            request.headerFields.setValue(IfNoneMatch.entityTags([eTag]))
        }
        return request
    }
}
