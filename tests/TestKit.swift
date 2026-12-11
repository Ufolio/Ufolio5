import Foundation

/// A tiny test runner: the Command Line Tools ship neither XCTest nor Swift Testing.
nonisolated(unsafe) var passed = 0
nonisolated(unsafe) var failed = 0
nonisolated(unsafe) private var currentFailures = 0

func expect(_ ok: @autoclosure () throws -> Bool, _ what: String, file: String = #file, line: Int = #line) {
    let result = (try? ok()) ?? false
    if !result {
        currentFailures += 1
        print("    ✗ \(what)  (\((file as NSString).lastPathComponent):\(line))")
    }
}

func test(_ name: String, _ body: () throws -> Void) {
    currentFailures = 0
    do { try body() } catch { currentFailures += 1; print("    ✗ threw \(error)") }
    if currentFailures == 0 { passed += 1 } else { failed += 1; print("  FAIL \(name)") }
}
