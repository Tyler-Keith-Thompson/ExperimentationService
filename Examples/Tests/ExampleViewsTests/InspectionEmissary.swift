// The tests run on the Mac; Linux builds this target without ViewInspector.
#if os(macOS)
import ViewInspector
@testable import ExampleViews

extension Inspection: InspectionEmissary { }
#endif
