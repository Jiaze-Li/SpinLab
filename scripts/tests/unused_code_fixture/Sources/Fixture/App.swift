import AppKit
import Foundation
import SwiftUI

// `@main` entry point: used by the system.
@main
struct FixtureApp {
    static func main() {
        let delegate = WindowCloser()
        let window = NSWindow()
        window.delegate = delegate
        let record = try? JSONDecoder().decode(Record.self, from: Data("{}".utf8))
        print(record as Any)
        let runner: Runner = PrintingRunner()
        runner.run()
        let target = SelectorTarget()
        let button = NSButton()
        button.target = target
        button.action = #selector(SelectorTarget.pressed(_:))
        print(FixtureView())
        print(usedHelper())
    }
}

// System delegate callbacks: called by AppKit, never by our code.
final class WindowCloser: NSObject, NSWindowDelegate {
    func windowShouldClose(_ sender: NSWindow) -> Bool { true }
    func windowWillClose(_ notification: Notification) {}
}

// Codable members and coding keys: part of the data format.
struct Record: Codable {
    let title: String
    let count: Int
    enum CodingKeys: String, CodingKey {
        case title
        case count = "n"
    }
}

// A protocol requirement's implementation, reached through the protocol.
protocol Runner {
    func run()
}

struct PrintingRunner: Runner {
    func run() { print("run") }
}

// An `@objc` action reached through a selector.
final class SelectorTarget: NSObject {
    @objc func pressed(_ sender: Any?) {}
}

// SwiftUI `body` and previews.
struct FixtureView: View {
    var body: some View { Text("fixture") }
}

struct FixtureView_Previews: PreviewProvider {
    static var previews: some View { FixtureView() }
}

func usedHelper() -> Int { 1 }

// Reported: nothing calls these.
func unusedHelper() -> Int { 2 }

// Reported: only a test calls it.
func testOnlyHelper() -> Int { 3 }

struct UnusedType {
    var unusedProperty = 0
}
