#if os(watchOS)
    import Combine
    import SwiftUI

    /// The views ViewInspector hosts in the watchOS host app, one above another, each as long as its
    /// test hosts it.
    struct HostedViews: View {
        let subject: CurrentValueSubject<[(String, AnyView)], Never>
        @State private var views: [(String, AnyView)] = []

        var body: some View {
            ZStack {
                ForEach(views, id: \.0) { $0.1 }
            }
            .onReceive(subject) { views = $0 }
        }
    }
#endif
