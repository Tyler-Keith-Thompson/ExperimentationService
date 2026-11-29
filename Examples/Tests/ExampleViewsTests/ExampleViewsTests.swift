import ExampleViews
import Greetings
import Testing

@Suite struct ExampleViewsTests {
    @Test func `The example apps open by greeting the world casually`() throws {
        let expected = "Hi, World!"

        let actual = try Greeting.example().text

        #expect(actual == expected)
    }
}
