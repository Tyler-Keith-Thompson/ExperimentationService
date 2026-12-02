// The samples of the Reporting exposures article
// (ExperimentationService.docc/ReportingExposures.md), copied verbatim, so the article cannot
// drift from the code. A line the article follows with a `// value` comment is wrapped in an
// assertion of that value. They live here rather than in ExperimentationServiceTests because only
// this target may depend on Traffluent.

import Events
import FeatureFlags
import FeatureFlagsTraffluent
import Sessions
import Trackers
import Testing

@Suite("Reporting exposures article", .timeLimit(.minutes(1)))
struct ReportingExposuresArticleTests {
    struct PrintingReporter: ExposureReporter {
        func report(_ exposure: Exposure) {
            print(exposure.key, exposure.value, exposure.reason)
        }
    }

    @Test("The article's reporter of its own builds a client whose value(of:) and evaluation(of:) both give the value")
    func whatCountsAsAnExposure() {
        let client = FlagClient(
            vendor: StaticVendor(["new-checkout": .bool(true)]),
            reporter: PrintingReporter()
        )
        let expected = true

        let actualValue = client.value(of: FeatureFlag("new-checkout", default: false))
        let actualEvaluation = client.evaluation(of: FeatureFlag("new-checkout", default: false)).value

        #expect(actualValue == expected)
        #expect(actualEvaluation == expected)
    }

    @Test("Two equal reads through TrackerExposureReporter track one flag_exposed")
    func sendThemThroughTraffluent() async {
        let tracker = Tracker()
        let client = FlagClient(
            vendor: StaticVendor(["new-checkout": .bool(true)]),
            reporter: TrackerExposureReporter(tracker: tracker)
        )
        let expectedValue = true
        let expectedNames = ["flag_exposed"]

        let actualFirst = client.value(of: FeatureFlag("new-checkout", default: false))
        let actualSecond = client.value(of: FeatureFlag("new-checkout", default: false))
        await tracker.finish()
        var actualNames: [String] = []
        for await record in tracker.records {
            actualNames.append(record.name)
        }

        #expect(actualFirst == expectedValue)
        #expect(actualSecond == expectedValue)
        #expect(actualNames == expectedNames)
    }

    @Test("Reads while experiments is denied, then one after the grant, deliver one flag_exposed")
    func consentAndSessions() async {
        let consent = Consent([FlagExposed.consentCategory: .denied])
        let reporter = TrackerExposureReporter(consent: consent) { sessionChanges in
            Tracker(consent: consent, enrichers: [.sessions(), sessionChanges])
        }
        let client = FlagClient(
            vendor: StaticVendor(["new-checkout": .bool(true)]),
            reporter: reporter
        )
        let expectedValue = true
        let expectedCount = 1

        let actualDenied = client.value(of: FeatureFlag("new-checkout", default: false))
        consent.grant(FlagExposed.consentCategory)
        let actualGranted = client.value(of: FeatureFlag("new-checkout", default: false))
        await reporter.tracker.finish()
        var actualCount = 0
        for await record in reporter.tracker.records where record.event is FlagExposed {
            actualCount += 1
        }

        #expect(actualDenied == expectedValue)
        #expect(actualGranted == expectedValue)
        #expect(actualCount == expectedCount)
    }
}
