import SwiftUI

/// The app the hosted watchOS, tvOS and visionOS simulator tests run inside (HOSTED_SIMULATOR_TESTS
/// in scripts/modules.py). UIKit needs a running application to give windows a scene; this one shows
/// nothing of its own. On watchOS, where a test can't make a window, it shows the views
/// ViewInspector hosts.
@main
struct TestHostApp: App {
    #if os(watchOS)
        @WKApplicationDelegateAdaptor(TestHostDelegate.self) private var delegate
    #endif

    var body: some Scene {
        WindowGroup {
            #if os(watchOS)
                HostedViews(subject: delegate.testViewSubject)
            #else
                EmptyView()
            #endif
        }
    }
}
