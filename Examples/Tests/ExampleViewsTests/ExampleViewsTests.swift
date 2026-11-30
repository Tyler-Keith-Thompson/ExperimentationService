import ExampleViews
import FeatureFlags
import Testing

@Suite struct ExampleViewsTests {
    @Test func `The example apps open with the greeting the static vendor holds`() {
        let expected = FlagEvaluation(value: "Hello, World!", reason: .resolved(by: "StaticVendor"))

        let actual = FlagClient.example.evaluation(of: .greeting)

        #expect(actual == expected)
    }
}
