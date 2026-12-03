#if os(WASI)
    import Testing

    // On WASI the time limit's timer holds the one thread, and the body it stalls runs on
    // cancelled. `just wasi-test` bounds each run with --timeout instead. `minutes(_:)` takes an
    // Int, not `some BinaryInteger`, so the compiler prefers it to Swift Testing's.
    struct TimeLimitOnWASI {
        static func minutes(_ minutes: Int) -> Self { Self() }
    }

    extension Trait where Self == ConditionTrait {
        static func timeLimit(_ timeLimit: TimeLimitOnWASI) -> Self {
            .enabled(if: true)
        }
    }
#endif
