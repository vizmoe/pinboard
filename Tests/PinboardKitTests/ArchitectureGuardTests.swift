import Foundation
import XCTest

/// Mechanically enforces PinboardKit's domain DAG, boundary invariants,
/// file-size ceiling, suppression budget, and narrow public surface — plus
/// negative-control fixtures proving every guard actually fails on violations.
final class ArchitectureGuardTests: XCTestCase {
    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private var checkerScript: URL {
        repoRoot.appendingPathComponent("scripts/check-architecture.py")
    }

    private func runChecker(root: URL) throws -> (exitCode: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [checkerScript.path, "--root", root.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(decoding: data, as: UTF8.self)
        return (process.terminationStatus, output)
    }

    private func withTempFixture(_ files: [String: String], body: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("PinboardArchGuard-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        for (relPath, contents) in files {
            let url = root.appendingPathComponent("Sources/PinboardKit").appendingPathComponent(relPath)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try contents.write(to: url, atomically: true, encoding: .utf8)
        }
        try body(root)
    }

    private func writeFixtureFile(root: URL, relPath: String, contents: String) throws {
        let url = root.appendingPathComponent("Sources/PinboardKit").appendingPathComponent(relPath)
        try contents.write(to: url, atomically: true, encoding: .utf8)
    }

    // MARK: - Live repository check

    func testRepositoryPassesAllArchitectureGuards() throws {
        let result = try runChecker(root: repoRoot)
        XCTAssertEqual(result.exitCode, 0, "Architecture guard failed:\n\(result.output)")
    }

    // MARK: - Negative controls (Keel §6)

    func testNegativeControlCatchesDisallowedEdgeAndCycle() throws {
        try withTempFixture([
            "Core/CoreType.swift": "struct CoreType {}\n",
            "App/AppEntry.swift": "final class AppEntry { let core = CoreType() }\n"
        ]) { root in
            XCTAssertEqual(try runChecker(root: root).exitCode, 0)

            // Plant reverse Core -> App cycle.
            try writeFixtureFile(
                root: root,
                relPath: "Core/CoreType.swift",
                contents: "struct CoreType { let leak: AppEntry? = nil }\n"
            )
            let failed = try runChecker(root: root)
            XCTAssertNotEqual(failed.exitCode, 0)
            XCTAssertTrue(failed.output.contains("[DAG]"), failed.output)
            XCTAssertTrue(failed.output.contains("cycle"), failed.output)

            // Restore and verify clean pass.
            try writeFixtureFile(root: root, relPath: "Core/CoreType.swift", contents: "struct CoreType {}\n")
            XCTAssertEqual(try runChecker(root: root).exitCode, 0)
        }
    }

    func testNegativeControlCatchesWindowsAndHistoryBoundaryLeaks() throws {
        try withTempFixture([
            "Core/Model.swift": "struct Model {}\n",
            "Windows/WindowHost.swift": "final class WindowHost { let m = Model() }\n",
            "Text/TextPinView.swift": "final class TextPinView {}\n",
            "Image/ImagePinView.swift": "final class ImagePinView {}\n",
            "History/HistoryModel.swift": "final class HistoryModel { let m = Model() }\n"
        ]) { root in
            XCTAssertEqual(try runChecker(root: root).exitCode, 0)

            // Plant Windows -> TextPinView leak.
            try writeFixtureFile(
                root: root,
                relPath: "Windows/WindowHost.swift",
                contents: "final class WindowHost { var bad: TextPinView? }\n"
            )
            let windowsFail = try runChecker(root: root)
            XCTAssertNotEqual(windowsFail.exitCode, 0)
            XCTAssertTrue(windowsFail.output.contains("[BOUNDARY]"), windowsFail.output)

            try writeFixtureFile(
                root: root,
                relPath: "Windows/WindowHost.swift",
                contents: "final class WindowHost { let m = Model() }\n"
            )
            XCTAssertEqual(try runChecker(root: root).exitCode, 0)

            // Plant History -> ImagePinView leak (even though History -> Image is allowed for ImageCompositor).
            try writeFixtureFile(
                root: root,
                relPath: "History/HistoryModel.swift",
                contents: "final class HistoryModel { func make() -> ImagePinView? { nil } }\n"
            )
            let historyFail = try runChecker(root: root)
            XCTAssertNotEqual(historyFail.exitCode, 0)
            XCTAssertTrue(historyFail.output.contains("[BOUNDARY]"), historyFail.output)

            try writeFixtureFile(
                root: root,
                relPath: "History/HistoryModel.swift",
                contents: "final class HistoryModel { let m = Model() }\n"
            )
            XCTAssertEqual(try runChecker(root: root).exitCode, 0)
        }
    }

    func testNegativeControlCatchesFileSizeAndSuppressionBudgetViolations() throws {
        try withTempFixture([
            "Core/Sample.swift": "struct Sample {}\n"
        ]) { root in
            XCTAssertEqual(try runChecker(root: root).exitCode, 0)

            // Exceed 500 LOC ceiling.
            let oversized = "struct Sample {\n" + String(repeating: "    let x = 1\n", count: 500) + "}\n"
            try writeFixtureFile(root: root, relPath: "Core/Sample.swift", contents: oversized)
            let sizeFail = try runChecker(root: root)
            XCTAssertNotEqual(sizeFail.exitCode, 0)
            XCTAssertTrue(sizeFail.output.contains("[COMPLEXITY]"), sizeFail.output)

            // Plant try!, as!, and @unchecked Sendable.
            for snippet in [
                "struct Sample { func f() { _ = try! JSONEncoder().encode([1]) } }\n",
                "struct Sample { func f(_ v: Any) -> Int { v as! Int } }\n",
                "final class Sample: @unchecked Sendable {}\n"
            ] {
                try writeFixtureFile(root: root, relPath: "Core/Sample.swift", contents: snippet)
                let suppressionFail = try runChecker(root: root)
                XCTAssertNotEqual(suppressionFail.exitCode, 0, "Expected failure for: \(snippet)")
                XCTAssertTrue(suppressionFail.output.contains("[COMPLEXITY]"), suppressionFail.output)
            }

            // Strings/comments mentioning those tokens must NOT false-positive.
            let safe = """
            // try! as! @unchecked Sendable
            struct Sample { let note = "try! as! @unchecked Sendable" }
            """
            try writeFixtureFile(root: root, relPath: "Core/Sample.swift", contents: safe)
            XCTAssertEqual(try runChecker(root: root).exitCode, 0)
        }
    }

    func testNegativeControlCatchesUnauthorizedPublicSurface() throws {
        try withTempFixture([
            "Core/InternalThing.swift": "struct InternalThing {}\n",
            "App/AppDelegate.swift": "public final class AppDelegate {}\n"
        ]) { root in
            XCTAssertEqual(try runChecker(root: root).exitCode, 0)

            try writeFixtureFile(
                root: root,
                relPath: "Core/InternalThing.swift",
                contents: "public struct InternalThing {}\n"
            )
            let pubFail = try runChecker(root: root)
            XCTAssertNotEqual(pubFail.exitCode, 0)
            XCTAssertTrue(pubFail.output.contains("[PUBLIC_API]"), pubFail.output)

            try writeFixtureFile(
                root: root,
                relPath: "Core/InternalThing.swift",
                contents: "struct InternalThing {}\n"
            )
            XCTAssertEqual(try runChecker(root: root).exitCode, 0)
        }
    }

    func testNegativeControlCatchesInterpolatedDependenciesSuppressionsAndAttributedDeclarations() throws {
        try withTempFixture([
            "Core/CoreModel.swift": "struct CoreModel {}\n",
            "App/AppEntry.swift": "@MainActor final class AppEntry { let c = CoreModel() }\n"
        ]) { root in
            XCTAssertEqual(try runChecker(root: root).exitCode, 0)

            // 1. Plain string literal mentioning AppEntry (and raw string with literal \(AppEntry.self)) must pass.
            try writeFixtureFile(
                root: root,
                relPath: "Core/CoreModel.swift",
                contents: """
                struct CoreModel {
                    let literal = "AppEntry"
                    let rawLiteral = #"\\(AppEntry.self)"#
                }
                """
            )
            XCTAssertEqual(try runChecker(root: root).exitCode, 0)

            // 2. Single-line string interpolation referencing @MainActor AppEntry must fail [DAG].
            try writeFixtureFile(
                root: root,
                relPath: "Core/CoreModel.swift",
                contents: "struct CoreModel { let leak = \"\\(AppEntry.self)\" }\n"
            )
            let singleInterp = try runChecker(root: root)
            XCTAssertNotEqual(singleInterp.exitCode, 0)
            XCTAssertTrue(singleInterp.output.contains("[DAG]"), singleInterp.output)

            // 3. Multiline and nested interpolation referencing AppEntry must fail [DAG].
            try writeFixtureFile(
                root: root,
                relPath: "Core/CoreModel.swift",
                contents: """
                struct CoreModel {
                    let leak = \"\"\"
                    outer \\("inner \\(AppEntry.self)")
                    \"\"\"
                }
                """
            )
            let nestedInterp = try runChecker(root: root)
            XCTAssertNotEqual(nestedInterp.exitCode, 0)
            XCTAssertTrue(nestedInterp.output.contains("[DAG]"), nestedInterp.output)

            // 4. Raw string interpolation \#(...) referencing AppEntry must fail [DAG].
            try writeFixtureFile(
                root: root,
                relPath: "Core/CoreModel.swift",
                contents: "struct CoreModel { let leak = #\"raw \\#(AppEntry.self)\"# }\n"
            )
            let rawInterp = try runChecker(root: root)
            XCTAssertNotEqual(rawInterp.exitCode, 0)
            XCTAssertTrue(rawInterp.output.contains("[DAG]"), rawInterp.output)

            // 5. Forbidden suppression inside interpolation must fail [COMPLEXITY].
            try writeFixtureFile(
                root: root,
                relPath: "Core/CoreModel.swift",
                contents: "struct CoreModel { func f() -> String { \"\\(try! JSONEncoder().encode([1]))\" } }\n"
            )
            let suppressionInterp = try runChecker(root: root)
            XCTAssertNotEqual(suppressionInterp.exitCode, 0)
            XCTAssertTrue(suppressionInterp.output.contains("[COMPLEXITY]"), suppressionInterp.output)

            // 6. Same-line @Attribute on unauthorized public type or public extension must fail [PUBLIC_API].
            for snippet in [
                "@MainActor public struct CoreModel {}\n",
                "public extension String {}\n"
            ] {
                try writeFixtureFile(root: root, relPath: "Core/CoreModel.swift", contents: snippet)
                let pubAttr = try runChecker(root: root)
                XCTAssertNotEqual(pubAttr.exitCode, 0, "Expected failure for: \(snippet)")
                XCTAssertTrue(pubAttr.output.contains("[PUBLIC_API]"), pubAttr.output)
            }
        }
    }
}
