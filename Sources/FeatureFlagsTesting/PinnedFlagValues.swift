import FeatureFlags

// The flag values the running test pins, which every TestVendor answers first. A task local
// reaches the test's body and the tasks it starts, and no other test, which is what lets tests
// that pin different values run in parallel against one shared vendor.
enum PinnedFlagValues {
    @TaskLocal static var current: [String: FlagValue] = [:]
}
