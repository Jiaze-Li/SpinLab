import SwiftUI

extension EnvironmentValues {
    /// The app-wide state object, injected once by App. An area never names its type: it reads the
    /// object through the protocol it declares itself (for example `LibraryAppContext`), which App implements.
    @Entry var appContext: AnyObject? = nil
}

/// Reads the injected app object as the area's own context protocol:
/// `@AppContext private var appState: any LibraryAppContext`.
@MainActor
@propertyWrapper
struct AppContext<Context>: DynamicProperty {
    @Environment(\.appContext) private var object

    init() {}

    var wrappedValue: Context {
        guard let context = object as? Context else {
            preconditionFailure("No app object implementing \(Context.self) is in the environment.")
        }
        return context
    }
}
