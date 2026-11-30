extension FlagClient {
    /// The variant `experiment` assigns for `context`, and why.
    ///
    /// The variant resolves as ``evaluation(of:in:)`` resolves `experiment`'s ``Experiment/flag``,
    /// so a variant the vendor names that the variant type doesn't have gives the control
    /// variant, for reason ``FlagEvaluation/Reason/error(_:)``.
    ///
    /// - Parameters:
    ///   - experiment: The experiment to assign.
    ///   - context: The subject the variant is assigned to.
    /// - Returns: The assigned variant, or the control variant with the reason the vendor's answer
    ///   wasn't used.
    public func assignment<Variant>(
        of experiment: Experiment<Variant>,
        in context: EvaluationContext = EvaluationContext()
    ) -> FlagEvaluation<Variant> {
        evaluation(of: experiment.flag, in: context)
    }

    /// The variant `experiment` assigns for `context`.
    ///
    /// - Parameters:
    ///   - experiment: The experiment to assign.
    ///   - context: The subject the variant is assigned to.
    /// - Returns: The assigned variant, or the control variant.
    public func variant<Variant>(
        of experiment: Experiment<Variant>,
        in context: EvaluationContext = EvaluationContext()
    ) -> Variant {
        assignment(of: experiment, in: context).value
    }

    /// The variant `experiment` assigns for `context`, then the variant again each time it
    /// changes, as ``values(of:in:)`` streams `experiment`'s ``Experiment/flag``.
    ///
    /// - Parameters:
    ///   - experiment: The experiment to assign.
    ///   - context: The subject the variant is assigned to.
    /// - Returns: A sequence of the assigned variants, which ends as ``values(of:in:)``'s does.
    /// - Throws: What ``values(of:in:)`` throws.
    public func variants<Variant: Equatable>(
        of experiment: Experiment<Variant>,
        in context: EvaluationContext = EvaluationContext()
    ) -> some AsyncSequence<Variant, any Error> {
        values(of: experiment.flag, in: context)
    }
}
