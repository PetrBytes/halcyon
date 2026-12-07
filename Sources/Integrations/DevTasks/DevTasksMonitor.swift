import Darwin
import Foundation
import Observation
import SystemMetrics

/// A build, compiler run or long terminal command that is running now.
public struct DevTask: Identifiable, Equatable, Sendable {
    public enum Kind: Sendable { case build, job }

    public let id: Int32
    public var kind: Kind
    /// "swift build", "Gradle deploy", "g++ sol.cpp", "npm run dev".
    public var title: String
    /// The project folder it runs in.
    public var project: String?
    public var branch: String?
    public var started: Date
    /// CPU use of the task and everything it started, in percent of one core.
    public var cpu: Double
}

/// A task that ended in the last few minutes.
public struct FinishedDevTask: Identifiable, Equatable, Sendable {
    public let id: Int32
    public var kind: DevTask.Kind
    public var title: String
    public var project: String?
    public var duration: TimeInterval
    public var ended: Date
}

/// Builds and terminal jobs for the Dev Tasks widget, read from the process table: build
/// tools (swift build, xcodebuild, Gradle, make, cargo, compilers…) wherever they run, and
/// commands that have run in a terminal for more than a few seconds. Samples every two
/// seconds while a widget shows it, and not at all otherwise.
@MainActor @Observable
public final class DevTasksMonitor: Monitor {
    public static let shared = DevTasksMonitor()

    @ObservationIgnored public let schedule = SampleSchedule(every: .seconds(2))
    public private(set) var running: [DevTask] = []
    public private(set) var finished: [FinishedDevTask] = []

    @ObservationIgnored private let scanner = ProcessScanner()

    private init() {
        schedule.onTick = { [weak self] in await self?.refresh() }
        schedule.onStop = { [weak self] in
            guard let self else { return }
            let scanner = self.scanner
            Task { await MetricsQueue.run { scanner.reset() } }
        }
    }

    private func refresh() async {
        let scanner = self.scanner
        let result = await MetricsQueue.run { scanner.scan() }
        guard schedule.isActive else { return }
        if result.running != running { running = result.running }
        let now = Date()
        var done = (result.finished + finished).filter { now.timeIntervalSince($0.ended) < 15 * 60 }
        if done.count > 6 { done = Array(done.prefix(6)) }
        if done != finished { finished = done }
    }
}

/// Reads the process table. Keeps state between scans (CPU baselines, arguments, git
/// branches), so it must only be used from `MetricsQueue`.
final class ProcessScanner: @unchecked Sendable {
    struct Result {
        var running: [DevTask] = []
        var finished: [FinishedDevTask] = []
    }

    private struct Proc {
        var pid: Int32
        var ppid: Int32
        var name: String
        var hasTTY: Bool
        var started: TimeInterval
    }

    private var cpuBaseline: [Int32: (ns: UInt64, wall: UInt64)] = [:]
    private var argCache: [Int32: (started: TimeInterval, args: [String])] = [:]
    private var branchCache: [String: (branch: String?, read: TimeInterval)] = [:]
    private var tracked: [Int32: DevTask] = [:]
    private let timebase: (numer: UInt64, denom: UInt64) = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return (UInt64(max(info.numer, 1)), UInt64(max(info.denom, 1)))
    }()
    private let uid = getuid()

    func reset() {
        cpuBaseline.removeAll()
        argCache.removeAll()
        tracked.removeAll()
    }

    func scan() -> Result {
        let procs = listProcesses()
        var byPID: [Int32: Proc] = [:]
        var children: [Int32: [Int32]] = [:]
        for p in procs {
            byPID[p.pid] = p
            children[p.ppid, default: []].append(p.pid)
        }
        let now = Date().timeIntervalSince1970
        var result = Result()
        var seen = Set<Int32>()
        for p in procs {
            guard let classified = classify(p, parent: byPID[p.ppid], now: now) else { continue }
            let (kind, title) = classified
            seen.insert(p.pid)
            let cwd = Self.workingDirectory(p.pid)
            let task = DevTask(id: p.pid, kind: kind, title: title,
                               project: cwd.map { ($0 as NSString).lastPathComponent },
                               branch: cwd.flatMap { branch(for: $0, now: now) },
                               started: Date(timeIntervalSince1970: p.started),
                               cpu: cpu(ofTree: p.pid, children: children))
            tracked[p.pid] = task
            result.running.append(task)
        }
        for (pid, task) in tracked where !seen.contains(pid) {
            tracked[pid] = nil
            let duration = now - task.started.timeIntervalSince1970
            if duration >= 3 {
                result.finished.append(FinishedDevTask(id: pid, kind: task.kind, title: task.title,
                                                       project: task.project, duration: duration, ended: Date()))
            }
        }
        let live = Set(procs.map(\.pid))
        cpuBaseline = cpuBaseline.filter { live.contains($0.key) }
        argCache = argCache.filter { live.contains($0.key) }
        result.running.sort { $0.started < $1.started }
        return result
    }

    // MARK: Classifying

    private static let buildTools: [String: String] = [
        "swift-build": "swift build", "swift-test": "swift test", "swift-run": "swift run",
        "xcodebuild": "xcodebuild", "make": "make", "gmake": "make", "cmake": "cmake", "ninja": "ninja",
        "cargo": "cargo", "go": "go", "bazel": "bazel", "mvn": "Maven", "tsc": "tsc", "msbuild": "msbuild",
        "flutter": "flutter", "pod": "pod", "dotnet": "dotnet",
    ]
    private static let compilers: Set<String> = ["clang", "clang++", "gcc", "g++", "cc", "c++", "swiftc", "javac", "rustc", "kotlinc"]
    private static let shells: Set<String> = ["zsh", "bash", "sh", "fish", "tcsh", "csh", "ksh", "dash", "nu", "pwsh", "login", "-zsh", "-bash"]
    private static let interactive: Set<String> = [
        "vim", "nvim", "vi", "nano", "emacs", "less", "more", "man", "top", "htop", "btop", "ssh", "mosh",
        "tmux", "screen", "claude", "git", "fzf", "lazygit", "zellij", "sudo", "watch", "tail", "ps", "codex",
        "python3", "python", "node", "irb", "ghci", "lldb", "gdb", "mc", "ranger", "yazi", "nnn", "ncdu",
    ]
    private static let interpreters: Set<String> = ["java", "node", "python3", "python", "ruby", "bun", "deno"]

    private func classify(_ p: Proc, parent: Proc?, now: TimeInterval) -> (DevTask.Kind, String)? {
        let name = p.name
        let parentName = parent?.name ?? ""
        let parentIsTool = Self.buildTools[parentName] != nil || Self.compilers.contains(parentName)
            || Self.interpreters.contains(parentName)
        if let title = Self.buildTools[name] {
            return parentIsTool ? nil : (.build, title)   // show the driver, not its helpers
        }
        if Self.compilers.contains(name) {
            guard !parentIsTool, now - p.started >= 1 else { return nil }
            let source = arguments(p).dropFirst().first { Self.isSource($0) }
            return (.build, source.map { "\(name) \(($0 as NSString).lastPathComponent)" } ?? name)
        }
        if Self.interpreters.contains(name) {
            let args = arguments(p)
            if let title = Self.interpretedTitle(name, args) {
                let isGradleWrapper = title.hasPrefix("Gradle")
                guard isGradleWrapper || (p.hasTTY && Self.shells.contains(parentName) && now - p.started >= 5) else { return nil }
                return (isGradleWrapper || title.hasPrefix("npm run build") ? .build : .job, title)
            }
            return nil
        }
        // Anything else a terminal has been running for a while (./sol, a server, a script).
        guard p.hasTTY, Self.shells.contains(parentName), !Self.shells.contains(name),
              !Self.interactive.contains(name), now - p.started >= 5 else { return nil }
        return (.job, name)
    }

    private static func isSource(_ arg: String) -> Bool {
        guard !arg.hasPrefix("-") else { return false }
        let ext = (arg as NSString).pathExtension.lowercased()
        return ["c", "cc", "cpp", "cxx", "m", "mm", "swift", "java", "rs", "kt"].contains(ext)
    }

    /// Titles for Gradle, npm/yarn/pnpm scripts and Python scripts; nil for daemons and REPLs.
    static func interpretedTitle(_ name: String, _ args: [String]) -> String? {
        switch name {
        case "java":
            guard let main = args.firstIndex(where: { $0.hasSuffix("GradleWrapperMain") || $0.hasSuffix("GradleMain") }) else { return nil }
            let tasks = args[(main + 1)...].filter { !$0.hasPrefix("-") }.prefix(2)
            return tasks.isEmpty ? "Gradle" : "Gradle " + tasks.joined(separator: " ")
        case "node", "bun", "deno":
            guard args.count > 1 else { return nil }
            let script = (args[1] as NSString).lastPathComponent
            if ["npm", "npm-cli.js", "yarn", "yarn.js", "pnpm", "pnpm.cjs", "npx"].contains(script) {
                let tool = script.split(separator: ".").first.map(String.init) ?? script
                let rest = args.dropFirst(2).prefix(2).joined(separator: " ")
                return rest.isEmpty ? tool : "\(tool) \(rest)"
            }
            return script.hasSuffix(".js") || script.hasSuffix(".ts") || script.hasSuffix(".mjs") ? "node \(script)" : nil
        default:   // python, ruby
            guard let script = args.dropFirst().first(where: { !$0.hasPrefix("-") }) else { return nil }
            return "\(name) \((script as NSString).lastPathComponent)"
        }
    }

    // MARK: Process table

    private func listProcesses() -> [Proc] {
        let capacity = Int(proc_listallpids(nil, 0)) + 64
        guard capacity > 64 else { return [] }
        var pids = [Int32](repeating: 0, count: capacity)
        let count = Int(pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) })
        guard count > 0 else { return [] }
        var out: [Proc] = []
        out.reserveCapacity(64)
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        for pid in pids.prefix(min(count, capacity)) where pid > 0 {
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_uid == uid else { continue }
            var name = Self.string(fromTuple: &info.pbi_name)
            if name.isEmpty { name = Self.string(fromTuple: &info.pbi_comm) }
            let tty = info.e_tdev != UInt32.max && info.e_tdev != 0
            out.append(Proc(pid: pid, ppid: Int32(info.pbi_ppid), name: name, hasTTY: tty,
                            started: TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1e6))
        }
        return out
    }

    private static func string<T>(fromTuple tuple: inout T) -> String {
        withUnsafeBytes(of: &tuple) { raw in
            let bytes = raw.prefix { $0 != 0 }
            return String(decoding: bytes, as: UTF8.self)
        }
    }

    private static func workingDirectory(_ pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = string(fromTuple: &info.pvi_cdir.vip_path)
        return path.isEmpty || path == "/" ? nil : path
    }

    /// CPU use of a process and its descendants since the last scan, in percent of one core.
    private func cpu(ofTree root: Int32, children: [Int32: [Int32]]) -> Double {
        var stack = [root]
        var total: UInt64 = 0
        var visited = 0
        while let pid = stack.popLast(), visited < 400 {
            visited += 1
            var task = proc_taskinfo()
            let size = Int32(MemoryLayout<proc_taskinfo>.size)
            if proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, size) == size {
                total &+= (task.pti_total_user &+ task.pti_total_system) &* timebase.numer / timebase.denom
            }
            stack.append(contentsOf: children[pid] ?? [])
        }
        let wall = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        defer { cpuBaseline[root] = (total, wall) }
        guard let last = cpuBaseline[root], wall > last.wall, total >= last.ns else { return 0 }
        return Double(total - last.ns) / Double(wall - last.wall) * 100
    }

    private func arguments(_ p: Proc) -> [String] {
        if let cached = argCache[p.pid], cached.started == p.started { return cached.args }
        let args = Self.readArguments(p.pid)
        argCache[p.pid] = (p.started, args)
        return args
    }

    private static func readArguments(_ pid: Int32) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 256 * 1024
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return [] }
        let argc = buffer.withUnsafeBytes { Int($0.load(as: Int32.self)) }
        var i = 4
        while i < size, buffer[i] != 0 { i += 1 }   // executable path
        while i < size, buffer[i] == 0 { i += 1 }   // padding
        var args: [String] = []
        while args.count < min(argc, 64), i < size {
            let start = i
            while i < size, buffer[i] != 0 { i += 1 }
            args.append(String(decoding: buffer[start..<i], as: UTF8.self))
            i += 1
        }
        return args
    }

    /// The git branch of the repository containing `dir`, read from .git/HEAD (no git process).
    private func branch(for dir: String, now: TimeInterval) -> String? {
        if let cached = branchCache[dir], now - cached.read < 10 { return cached.branch }
        var found: String?
        var url = URL(fileURLWithPath: dir)
        for _ in 0..<12 {
            let git = url.appendingPathComponent(".git")
            var head = git.appendingPathComponent("HEAD")
            if let pointer = try? String(contentsOf: git, encoding: .utf8), pointer.hasPrefix("gitdir:") {
                // A worktree or submodule: .git is a file pointing at the real git dir.
                let path = pointer.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespacesAndNewlines)
                head = URL(fileURLWithPath: path, relativeTo: url).appendingPathComponent("HEAD")
            }
            if let text = try? String(contentsOf: head, encoding: .utf8) {
                let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
                found = line.hasPrefix("ref: refs/heads/") ? String(line.dropFirst("ref: refs/heads/".count))
                    : String(line.prefix(7))
                break
            }
            let parent = url.deletingLastPathComponent()
            if parent.path == url.path { break }
            url = parent
        }
        branchCache[dir] = (found, now)
        if branchCache.count > 64 { branchCache = branchCache.filter { now - $0.value.read < 60 } }
        return found
    }
}
