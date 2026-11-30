import FeatureFlags

#if canImport(SwiftUI)
import SwiftUI

/// The screen every example app shows: the greeting a flag holds.
public struct ExampleView: View {
    private let greeting: String

    /// A screen showing `greeting`.
    public init(greeting: String) {
        self.greeting = greeting
    }

    public var body: some View {
        Text(greeting)
            .font(.title)
            .padding()
    }
}
#endif

extension FeatureFlag where Value == String {
    /// The greeting the example apps open with.
    public static var greeting: Self {
        FeatureFlag("greeting", default: "Hello")
    }
}

extension FlagClient {
    /// The client the example apps read their flags from: a static vendor with every flag's value.
    public static let example = FlagClient(vendor: StaticVendor(["greeting": .string("Hello, World!")]))
}
