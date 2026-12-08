#if os(watchOS)
    import Combine
    import SwiftUI
    import WatchKit

    /// The watchOS host's application delegate, which holds the views ViewInspector hosts.
    ///
    /// ViewInspector's `ViewHosting.host` finds `testViewSubject` on the application delegate by
    /// reflection and sends it every view it hosts, keyed by the hosting test; `HostedViews` shows
    /// them. Its name and type are ViewInspector's (guide_watchOS.md), so neither may change.
    final class TestHostDelegate: NSObject, WKApplicationDelegate {
        let testViewSubject = CurrentValueSubject<[(String, AnyView)], Never>([])
    }
#endif
