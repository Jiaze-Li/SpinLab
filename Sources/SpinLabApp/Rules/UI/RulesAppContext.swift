import Foundation

/// What the Rules area needs from the running app. App implements it; Rules never names App's types.
@MainActor
protocol RulesAppContext: AnyObject {
    var rulesPanel: RulesManagementStore { get }
    func setRulesWindowOpen(_ isOpen: Bool)
    func configureRulesBook(at url: URL)
}
