extension FlagClient {
    /// The variant `experiment` assigns for `context`, and why.
    ///
    /// The variant resolves as ``evaluation(of:in:)`` resolves `experiment`'s ``Experiment/flag``,
    /// so a variant a vendor names that the variant type doesn't have passes the
    /// experiment to the next vendor, and gives the control variant, for reason
    /// ``FlagEvaluation/Reason/error(_:)``, when no vendor names one it has. Each call reports one
    /// ``Exposure`` of kind ``Exposure/Kind/experiment`` to ``reporter``.
    ///
    /// - Parameters:
    ///   - experiment: The experiment to assign.
    ///   - context: The subject the variant is assigned to.
    /// - Returns: The assigned variant, or the control variant with the reason no vendor's answer
    ///   was used.
    public func assignment<Variant>(
        of experiment: Experiment<Variant>,
        in context: EvaluationContext = EvaluationContext()
    ) -> FlagEvaluation<Variant> {
        reported(evaluation(of: experiment.flag, in: context), of: experiment.key, as: .experiment, in: context)
    }

    /// The variant `experiment` assigns for `context`.
    ///
    /// Each call reports one ``Exposure`` of kind ``Exposure/Kind/experiment`` to ``reporter``, as
    /// ``assignment(of:in:)`` does.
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
    /// Each element emitted reports one ``Exposure`` of kind ``Exposure/Kind/experiment`` to
    /// ``reporter``.
    ///
    /// - Parameters:
    ///   - experiment: The experiment to assign.
    ///   - context: The subject the variant is assigned to.
    /// - Returns: A sequence of the assigned variants, which ends as ``values(of:in:)``'s does.
    /// - Throws: What ``values(of:in:)`` throws.
    public func variants<Variant: Equatable>(
        of experiment: Experiment<Variant>,
        in context: EvaluationContext = EvaluationContext()
    ) -> some AsyncSequence<Variant, any Error> & Sendable {
        values(of: experiment.flag, as: .experiment, in: context)
    }
}
