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

    /// `request` as a bulk evaluation sends it: its body JSON, asking for JSON, and conditional on
    /// the entity tag held.
    func prepared(_ request: HTTPRequest) -> HTTPRequest {
        var request = request
        request.headerFields[.contentType] = "application/json"
        request.headerFields[.accept] = "application/json"
        if let eTag {
            request.headerFields.setValue(IfNoneMatch.entityTags([eTag]))
        }
        return request
    }
}
