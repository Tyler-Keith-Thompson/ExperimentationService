import Afluent
import AsyncAlgorithms

extension FlagClient {
    /// `evaluation`, after reporting it to ``reporter`` as an exposure of the flag or experiment
    /// `key`, read as `kind` for `context`.
    func reported<Value>(
        _ evaluation: FlagEvaluation<Value>,
        of key: String,
        as kind: Exposure.Kind,
        in context: EvaluationContext
    ) -> FlagEvaluation<Value> {
        reporter?.report(Exposure(key: key, evaluation: evaluation, kind: kind, context: context))
        return evaluation
    }

    /// The value of `flag` for `context`, then its value again each time it changes, each
    /// reported as an exposure of kind `kind` as it is emitted.
    func values<Value: Equatable>(
        of flag: FeatureFlag<Value>,
        as kind: Exposure.Kind,
        in context: EvaluationContext
    ) -> some AsyncSequence<Value, any Error> & Sendable {
        // Reported after removing repeats, so each value the listener gets is one exposure, and
        // a change that leaves the value as it was reports nothing, as it emits nothing.
        // `removeDuplicates` comes from swift-async-algorithms, as Afluent has none; it keeps a
        // Sendable base Sendable.
        evaluations(of: flag, in: context)
            .removeDuplicates { previous, next in previous.value == next.value }
            .handleEvents(receiveOutput: { evaluation in _ = reported(evaluation, of: flag.key, as: kind, in: context) })
            .map { @Sendable evaluation in evaluation.value }
    }
}
