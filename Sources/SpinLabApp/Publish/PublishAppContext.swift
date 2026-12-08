import Foundation

/// What the Publish area needs from the running app. App implements it; Publish never names App's types.
@MainActor
protocol PublishAppContext: AnyObject {
    var publish: PublishFeatureStore { get }
    var library: LibraryFeatureStore { get }
}
