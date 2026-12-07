import XCTest
@testable import Integrations

final class ByteScanTests: XCTestCase {
    func testParsesISOTimestamps() {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        for text in ["2026-12-07T09:26:13.568Z", "2024-02-29T23:59:59.001Z", "1999-01-01T00:00:00.000Z"] {
            let expected = formatter.date(from: text)!.timeIntervalSince1970
            XCTAssertEqual(Clock.epoch(iso: text)!, expected, accuracy: 0.001, text)
        }
        XCTAssertEqual(Clock.epoch(iso: "2026-12-07T10:00:00+01:00")!, Clock.epoch(iso: "2026-12-07T09:00:00Z")!)
        XCTAssertNil(Clock.epoch(iso: "yesterday"))
    }

    func testUnescapesJSONStrings() {
        let raw = Array(#"Fix \"fans\"\nnow é 🚀 \\ end"#.utf8)
        let text = raw.withUnsafeBufferPointer { ByteScan.unescape($0) }
        XCTAssertEqual(text, "Fix \"fans\"\nnow é 🚀 \\ end")
        let cut = Array(#"abc\u00"#.utf8)   // cut off mid-escape
        XCTAssertEqual(cut.withUnsafeBufferPointer { ByteScan.unescape($0) }, "abc")
    }
}

final class ClaudePricingTests: XCTestCase {
    func testPricesAndNames() {
        let million = TokenCounts(input: 1_000_000, output: 0)
        XCTAssertEqual(ClaudePricing.cost(model: "claude-opus-5-5", tokens: million), 4, accuracy: 1e-9)
        XCTAssertEqual(ClaudePricing.cost(model: "claude-opus-4-1-20250805", tokens: million), 15, accuracy: 1e-9)
        XCTAssertEqual(ClaudePricing.cost(model: "us.anthropic.claude-sonnet-5-5", tokens: million), 2, accuracy: 1e-9)
        XCTAssertEqual(ClaudePricing.cost(model: "claude-opus-5-5", tokens: million, fast: true), 8, accuracy: 1e-9)
        XCTAssertEqual(ClaudePricing.cost(model: "<synthetic>", tokens: million), 0)
        let cached = TokenCounts(input: 0, output: 0, cacheWrite5m: 1_000_000, cacheWrite1h: 1_000_000, cacheRead: 1_000_000)
        // Sonnet 5.5: 2 × 1.25 + 2 × 2 + 0.10
        XCTAssertEqual(ClaudePricing.cost(model: "claude-sonnet-5-5", tokens: cached), 6.6, accuracy: 1e-9)
        XCTAssertEqual(ClaudePricing.displayName(for: "claude-opus-5-5"), "Opus 5.5")
        XCTAssertEqual(ClaudePricing.displayName(for: "claude-3-5-sonnet-20241022"), "Sonnet 3.5")
        XCTAssertEqual(ClaudePricing.displayName(for: "claude-sonnet-4-20250514"), "Sonnet 4")
        XCTAssertEqual(ClaudePricing.displayName(for: "claude-fable-5-2[1m]"), "Fable 5.2")
    }
}

final class ClaudeUsageLedgerTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ledger-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func stamp(_ secondsAgo: Double) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: Date().addingTimeInterval(-secondsAgo))
    }

    private func assistant(id: String, request: String, model: String, input: Int, output: Int,
                           cacheWrite: Int = 0, cacheRead: Int = 0, toolUse: Bool, ago: Double) -> String {
        let content = toolUse
            ? #"[{"type":"tool_use","id":"toolu_1","name":"Bash","input":{"command":"ls","model":"fake"}}]"#
            : #"[{"type":"text","text":"Done. \"usage\":{\"input_tokens\":5}"}]"#
        return #"{"parentUuid":"p","isSidechain":false,"userType":"external","cwd":"/Users/p/halcyon","sessionId":"S1","version":"2.1.300","gitBranch":"main","message":{"id":"\#(id)","type":"message","role":"assistant","model":"\#(model)","content":\#(content),"stop_reason":null,"stop_sequence":null,"usage":{"input_tokens":\#(input),"cache_creation_input_tokens":\#(cacheWrite),"cache_read_input_tokens":\#(cacheRead),"output_tokens":\#(output),"cache_creation":{"ephemeral_5m_input_tokens":\#(cacheWrite),"ephemeral_1h_input_tokens":0},"service_tier":"standard"}},"requestId":"\#(request)","type":"assistant","uuid":"u-\#(id)","timestamp":"\#(stamp(ago))"}"#
    }

    func testCountsEachResponseOnceAndReadsIncrementally() throws {
        let file = dir.appendingPathComponent("S1.jsonl")
        let lines = [
            #"{"type":"summary","summary":"Quieter fan curve","leafUuid":"x"}"#,
            #"{"parentUuid":null,"isSidechain":false,"userType":"external","cwd":"/Users/p/halcyon","sessionId":"S1","version":"2.1.300","gitBranch":"main","type":"user","message":{"role":"user","content":"Make the fans quieter please"},"uuid":"u1","timestamp":"\#(stamp(60))"}"#,
            // One response written as two lines (thinking, then the tool call): count it once, with the larger output.
            assistant(id: "msg_A", request: "req_1", model: "claude-opus-5-5", input: 100, output: 10,
                      cacheWrite: 1000, cacheRead: 5000, toolUse: false, ago: 50),
            assistant(id: "msg_A", request: "req_1", model: "claude-opus-5-5", input: 100, output: 50,
                      cacheWrite: 1000, cacheRead: 5000, toolUse: true, ago: 49),
            // A tool result whose payload mentions usage must not be counted.
            #"{"parentUuid":"u-msg_A","isSidechain":false,"userType":"external","cwd":"/Users/p/halcyon","sessionId":"S1","version":"2.1.300","gitBranch":"main","type":"user","message":{"role":"user","content":[{"tool_use_id":"toolu_1","type":"tool_result","content":"ok"}]},"uuid":"u2","timestamp":"\#(stamp(40))","toolUseResult":{"usage":{"input_tokens":999999,"output_tokens":999999},"type":"assistant"}}"#,
            assistant(id: "msg_B", request: "req_2", model: "claude-sonnet-5-5", input: 200, output: 20, toolUse: false, ago: 30),
        ]
        let partial = assistant(id: "msg_C", request: "req_3", model: "claude-sonnet-5-5", input: 7, output: 3, toolUse: false, ago: 20)
        let split = partial.index(partial.startIndex, offsetBy: 40)
        try (lines.joined(separator: "\n") + "\n" + partial[..<split]).write(to: file, atomically: true, encoding: .utf8)

        let ledger = ClaudeUsageLedger(cutoff: Date().timeIntervalSince1970 - 86400)
        ledger.ingestFile(at: file.path)
        var snap = ledger.snapshot()
        XCTAssertEqual(snap.today.messages, 2)
        XCTAssertEqual(snap.today.tokens.total, 100 + 1000 + 5000 + 50 + 200 + 20)
        XCTAssertEqual(snap.today.tokens.output, 70)
        // Opus 5.5: 100×4 + 50×20 + 5000×0.2 + 1000×5; Sonnet 5.5: 200×2 + 20×10 (per million)
        XCTAssertEqual(snap.today.cost, (7400.0 + 600.0) / 1e6, accuracy: 1e-12)
        XCTAssertEqual(snap.week, snap.today)
        XCTAssertEqual(snap.daily.count, 7)
        XCTAssertEqual(snap.daily.last?.totals, snap.today)

        let session = try XCTUnwrap(snap.sessions.first)
        XCTAssertEqual(session.id, "S1")
        XCTAssertEqual(session.title, "Quieter fan curve")
        XCTAssertEqual(session.project, "halcyon")
        XCTAssertEqual(session.branch, "main")
        XCTAssertEqual(session.model, "Sonnet 5.5")
        XCTAssertTrue(session.awaitingUser)
        XCTAssertEqual(session.activity(), .waitingForYou)

        // The rest of the unfinished line arrives, plus msg_B again (a resumed session copies history).
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((partial[split...] + "\n" + lines[5] + "\n").utf8))
        try handle.close()
        ledger.ingestFile(at: file.path)
        snap = ledger.snapshot()
        XCTAssertEqual(snap.today.messages, 3)
        XCTAssertEqual(snap.today.tokens.total, 6370 + 10)
        XCTAssertEqual(snap.models.map(\.model).sorted(), ["Opus 5.5", "Sonnet 5.5"])

        // Reading again with nothing new changes nothing.
        ledger.ingestFile(at: file.path)
        XCTAssertEqual(ledger.snapshot().today, snap.today)
    }

    func testFirstPromptBecomesTheTitle() throws {
        let file = dir.appendingPathComponent("S2.jsonl")
        let text = [
            #"{"cwd":"/tmp/x","sessionId":"S2","type":"user","message":{"role":"user","content":"<command-name>/clear</command-name>"},"isMeta":true,"timestamp":"\#(stamp(30))"}"#,
            #"{"cwd":"/tmp/x","sessionId":"S2","type":"user","message":{"role":"user","content":[{"type":"text","text":"  Write a segment tree\nwith lazy propagation"}]},"timestamp":"\#(stamp(20))"}"#,
        ].joined(separator: "\n") + "\n"
        try text.write(to: file, atomically: true, encoding: .utf8)
        let ledger = ClaudeUsageLedger(cutoff: 0)
        ledger.ingestFile(at: file.path)
        let session = try XCTUnwrap(ledger.snapshot().sessions.first)
        XCTAssertEqual(session.title, "Write a segment tree")
        XCTAssertFalse(session.awaitingUser)
        XCTAssertEqual(session.activity(), .working)
    }
}

final class ClaudeStatusHookTests: XCTestCase {
    private var home: URL!
    private var paths: ClaudePaths { ClaudePaths(home: home) }

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("home-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    func testParsesRateLimits() throws {
        let json = #"{"session_id":"abc","session_name":"Fan curve fixes","context_window":{"used_percentage":42.5},"rate_limits":{"five_hour":{"used_percentage":23.5,"resets_at":1738425600},"seven_day":{"used_percentage":41.2,"resets_at":1738857600}}}"#
        let status = try XCTUnwrap(ClaudeStatusHook.parse(Data(json.utf8), reportedAt: Date()))
        XCTAssertEqual(status.sessionID, "abc")
        XCTAssertEqual(status.name, "Fan curve fixes")
        XCTAssertEqual(status.contextPercent, 42.5)
        XCTAssertEqual(status.limits?.fiveHour?.usedPercent, 23.5)
        XCTAssertEqual(status.limits?.sevenDay?.resetsAt, Date(timeIntervalSince1970: 1738857600))
        // Both windows reset long ago, so nothing current is left.
        XCTAssertNil(status.limits?.current(now: Date()))
        XCTAssertNil(ClaudeStatusHook.parse(Data(#"{"session_id":"x"}"#.utf8), reportedAt: Date())?.limits)
    }

    func testInstallKeepsAndRestoresTheUsersStatusLine() throws {
        let original: [String: Any] = ["model": "opus", "statusLine": ["type": "command", "command": "echo prev-ok", "padding": 1]]
        try JSONSerialization.data(withJSONObject: original).write(to: paths.settings)
        XCTAssertFalse(ClaudeStatusHook.isInstalled(paths))

        try ClaudeStatusHook.install(paths)
        XCTAssertTrue(ClaudeStatusHook.isInstalled(paths))
        let settings = try XCTUnwrap(ClaudeStatusHook.readSettings(paths))
        XCTAssertEqual(settings["model"] as? String, "opus")
        let line = try XCTUnwrap(settings["statusLine"] as? [String: Any])
        XCTAssertEqual(line["padding"] as? Int, 1)
        XCTAssertTrue((line["command"] as? String)?.contains(ClaudeStatusHook.scriptName) == true)
        XCTAssertEqual(try String(contentsOf: paths.previousCommand, encoding: .utf8), "echo prev-ok")
        try ClaudeStatusHook.install(paths)   // installing twice keeps the user's command
        XCTAssertEqual(try String(contentsOf: paths.previousCommand, encoding: .utf8), "echo prev-ok")

        // Run the script the way Claude Code would.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [paths.script.path]
        process.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        input.fileHandleForWriting.write(Data(#"{"session_id":"sess-1","rate_limits":{"five_hour":{"used_percentage":12,"resets_at":4102444800}}}"#.utf8))
        try input.fileHandleForWriting.close()
        process.waitUntilExit()
        let printed = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertEqual(printed.trimmingCharacters(in: .whitespacesAndNewlines), "prev-ok")
        let saved = try Data(contentsOf: paths.latestStatus)
        XCTAssertEqual(ClaudeStatusHook.parse(saved, reportedAt: Date())?.limits?.fiveHour?.usedPercent, 12)
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.sessionStatusDir.appendingPathComponent("sess-1.json").path))

        try ClaudeStatusHook.uninstall(paths)
        XCTAssertFalse(ClaudeStatusHook.isInstalled(paths))
        let restored = try XCTUnwrap(ClaudeStatusHook.readSettings(paths)?["statusLine"] as? [String: Any])
        XCTAssertEqual(restored["command"] as? String, "echo prev-ok")
        XCTAssertEqual(restored["padding"] as? Int, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.script.path))
    }

    func testInstallWithoutSettingsAndUninstallRemovesTheKey() throws {
        try ClaudeStatusHook.install(paths)
        XCTAssertTrue(ClaudeStatusHook.isInstalled(paths))
        try ClaudeStatusHook.uninstall(paths)
        XCTAssertNil(ClaudeStatusHook.readSettings(paths)?["statusLine"])
    }
}

final class DownloadsTests: XCTestCase {
    func testPartialDownloads() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dl-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let bundle = dir.appendingPathComponent("movie.mp4.download")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let info: [String: Any] = ["DownloadEntryProgressBytesSoFar": 250, "DownloadEntryProgressTotalToLoad": 1000]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: bundle.appendingPathComponent("Info.plist"))
        let (done, total) = DownloadsFolder.partialProgress(bundle)
        XCTAssertEqual(done, 250)
        XCTAssertEqual(total, 1000)
        XCTAssertEqual(DownloadsFolder.finalName(bundle), "movie.mp4")
        XCTAssertEqual(DownloadsFolder.finalName(dir.appendingPathComponent("a.zip.crdownload")), "a.zip")

        let file = dir.appendingPathComponent("tool.zip")
        try Data("zip".utf8).write(to: file)
        let froms = try PropertyListSerialization.data(
            fromPropertyList: ["https://objects.cdn.example/tool.zip", "https://www.github.com/acme/tool"],
            format: .binary, options: 0)
        _ = froms.withUnsafeBytes { setxattr(file.path, "com.apple.metadata:kMDItemWhereFroms", $0.baseAddress, froms.count, 0, 0) }
        XCTAssertEqual(DownloadsFolder.sourceHost(file), "github.com")

        guard case let .ok(recent, partials) = DownloadsFolder.read(dir, limit: 5) else { return XCTFail("listing failed") }
        XCTAssertEqual(recent.map(\.name), ["tool.zip"])
        XCTAssertEqual(partials.map(\.lastPathComponent), ["movie.mp4.download"])
    }
}

final class DevTasksTests: XCTestCase {
    func testTitlesForInterpretedTools() {
        XCTAssertEqual(ProcessScanner.interpretedTitle("java", ["java", "-Xmx64m", "-cp", "gradle-wrapper.jar",
                                                                 "org.gradle.wrapper.GradleWrapperMain", "deploy", "--offline"]),
                       "Gradle deploy")
        XCTAssertNil(ProcessScanner.interpretedTitle("java", ["java", "org.gradle.launcher.daemon.bootstrap.GradleDaemon"]))
        XCTAssertEqual(ProcessScanner.interpretedTitle("node", ["node", "/opt/homebrew/bin/npm", "run", "dev"]), "npm run dev")
        XCTAssertEqual(ProcessScanner.interpretedTitle("python3", ["python3", "-u", "train.py"]), "python3 train.py")
        XCTAssertNil(ProcessScanner.interpretedTitle("node", ["node"]))
    }

    func testScanRunsCleanly() {
        let scanner = ProcessScanner()
        _ = scanner.scan()
        let second = scanner.scan()
        XCTAssertTrue(second.running.allSatisfy { $0.cpu >= 0 })
    }

    func testFormats() {
        XCTAssertEqual(IntegrationFormat.tokens(950), "950")
        XCTAssertEqual(IntegrationFormat.tokens(12_345), "12K")
        XCTAssertEqual(IntegrationFormat.tokens(1_234_567), "1.23M")
        XCTAssertEqual(IntegrationFormat.cost(3.456), "$3.46")
        XCTAssertEqual(IntegrationFormat.duration(135), "2m 15s")
        XCTAssertEqual(IntegrationFormat.duration(7300), "2h 1m")
    }
}
