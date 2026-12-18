// RAVE.app's work that needs no window (Foundation only): the account's RAVE
// paths, DCF records, processes and their markers, what the app writes to
// the launcher's log, starting `rave launcher --no-browser` and following it
// until its page answers, stopping it, the running sessions, and the
// commands of a shut down. RAVE.swift is the window, the menus and the
// dialogs. Stage app of installer/macos/build.sh compiles both into
// Contents/MacOS/RAVE.
//
// Everything here runs on the main thread, except the commands that
// runCommand() waits for on a queue of its own; their answers come back on
// the main thread (onMain(), see "The main thread" below).

import Darwin
import Foundation

// The account's RAVE folders, as ravemanager:::launcher_paths() names them.
// HOME decides, as it does for R.
struct RavePaths {
    let home: String

    static func current() -> RavePaths {
        let env = ProcessInfo.processInfo.environment["HOME"] ?? ""
        return RavePaths(home: env.isEmpty ? NSHomeDirectory() : env)
    }

    var logs: String { home + "/Library/Logs/RAVE" }
    var launcherLogs: String { logs + "/Launcher" }
    // The launcher's one log (launcher_paths()$launcher_log): the launcher's
    // own lines, the output of the commands it runs (`rave --log`), and what
    // this app writes there, the stdout and stderr of `rave launcher` and of
    // `rave session stop --all` and its own notes (ConsoleLog)
    var launcherLog: String { launcherLogs + "/launcher.log" }
    // The running launcher's record, which `rave launcher` writes
    var launcherRecord: String { launcherLogs + "/launcher.dcf" }
    // The launcher's settings for the account; the launcher writes it, this
    // app only reads the window size from it
    var settings: String { home + "/Library/Application Support/RAVE/LauncherApp/user-settings.dcf" }
}

// The fields of a one-record DCF file ("Field: value"; a line that starts
// with a space or a tab goes on the field before it; lines that start with
// # are comments). Empty when the file cannot be read.
func readDCF(_ path: String) -> [String: String] {
    guard let data = FileManager.default.contents(atPath: path) else {
        return [:]
    }
    let text = String(decoding: data, as: UTF8.self)
    var fields: [String: String] = [:]
    var last: String?
    for raw in text.components(separatedBy: "\n") {
        let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
        if line.hasPrefix("#") {
            continue
        }
        if line.trimmingCharacters(in: .whitespaces).isEmpty {
            if !fields.isEmpty {
                break
            }
            continue
        }
        if line.hasPrefix(" ") || line.hasPrefix("\t") {
            if let key = last {
                fields[key] = (fields[key] ?? "") + "\n" + line.trimmingCharacters(in: .whitespaces)
            }
            continue
        }
        guard let colon = line.firstIndex(of: ":") else {
            continue
        }
        let key = String(line[..<colon])
        fields[key] = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        last = key
    }
    return fields
}

// Now as ISO 8601 with the offset, as R's iso_time() writes it
// ("2026-12-14T15:31:02-05:00")
func isoNow() -> String {
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.dateFormat = "yyyy-MM-dd'T'HH:mm:ssxxx"
    return format.string(from: Date())
}

// A string as a JavaScript string literal (JSON-escaped, quotes included), so
// a path or an id never goes into a script as it is
func jsonString(_ value: String) -> String {
    guard let data = try? JSONSerialization.data(withJSONObject: [value], options: []) else {
        return "\"\""
    }
    let text = String(decoding: data, as: UTF8.self)
    guard text.count >= 2 else {
        return "\"\""
    }
    return String(text.dropFirst().dropLast())
}

// The build of the `rave` command at `rave` (<build>/bin/rave, links
// resolved, /Applications/rave/current included): its BuildId from
// <build>/BUILD, or "" when there is none
func raveBuildId(_ rave: String) -> String {
    let resolved = URL(fileURLWithPath: rave).resolvingSymlinksInPath()
    let build = resolved.deletingLastPathComponent().deletingLastPathComponent()
    return readDCF(build.appendingPathComponent("BUILD").path)["BuildId"] ?? ""
}

// ---- The main thread -------------------------------------------------------------
//
// Every answer the app waits for (a command's end, a launcher event, a poll,
// a stop timer) comes on the main thread from the main run loop in its
// common modes, never from DispatchQueue.main. AppKit runs the run loop
// again, in its modal panel mode (one of the common modes), inside the block
// that runs while an alert is up (NSAlert.runModal()) or while
// applicationShouldTerminate's .terminateLater waits for its reply. GCD's main
// queue is serial: a block queued there waits until the running one returns,
// so a shut down started from an alert would wait for itself forever. Each
// delivery is a one-shot timer of the main run loop: a nested loop fires
// every timer that is due, while CFRunLoopPerformBlock() would hold back the
// blocks queued in the same batch as the one that runs the nested loop.

// Runs `block` on the main thread after `seconds` (0: as soon as it can), as
// a one-shot timer of the main run loop in its common modes. Any thread may
// call it.
func mainTimer(after seconds: TimeInterval, _ block: @escaping () -> Void) {
    let timer = CFRunLoopTimerCreateWithHandler(kCFAllocatorDefault, CFAbsoluteTimeGetCurrent() + max(seconds, 0),
                                                0, 0, 0) { _ in
        block()
    }
    let loop = CFRunLoopGetMain()
    CFRunLoopAddTimer(loop, timer, .commonModes)
    CFRunLoopWakeUp(loop)
}

// Runs `block` on the main thread as soon as it can (see mainTimer())
func onMain(_ block: @escaping () -> Void) {
    mainTimer(after: 0, block)
}

// ---- Processes ---------------------------------------------------------------

// Whether a process with this id exists (a process of another account counts)
func processExists(_ pid: pid_t) -> Bool {
    guard pid > 0 else {
        return false
    }
    return kill(pid, 0) == 0 || errno == EPERM
}

// The account (effective user id) a process runs as, or nil when there is no
// such process (KERN_PROC_PID)
func processUid(_ pid: pid_t) -> uid_t? {
    guard pid > 0 else {
        return nil
    }
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&name, 4, &info, &size, nil, 0) == 0, size >= MemoryLayout<kinfo_proc>.stride else {
        return nil
    }
    return info.kp_eproc.e_ucred.cr_uid
}

// The arguments of a process of this account (KERN_PROCARGS2), or nil
func processArguments(_ pid: pid_t) -> [String]? {
    guard pid > 0 else {
        return nil
    }
    var argmax: Int32 = 0
    var argmaxSize = MemoryLayout<Int32>.size
    var argmaxName: [Int32] = [CTL_KERN, KERN_ARGMAX]
    guard sysctl(&argmaxName, 2, &argmax, &argmaxSize, nil, 0) == 0, argmax > 0 else {
        return nil
    }
    var buffer = [UInt8](repeating: 0, count: Int(argmax))
    var size = Int(argmax)
    var name: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
    guard sysctl(&name, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else {
        return nil
    }
    var argc: Int32 = 0
    withUnsafeMutableBytes(of: &argc) { raw in
        for i in 0..<MemoryLayout<Int32>.size {
            raw[i] = buffer[i]
        }
    }
    var index = MemoryLayout<Int32>.size
    // The program's path, then the padding after it
    while index < size && buffer[index] != 0 {
        index += 1
    }
    while index < size && buffer[index] == 0 {
        index += 1
    }
    var args: [String] = []
    while args.count < Int(argc) && index < size {
        let start = index
        while index < size && buffer[index] != 0 {
            index += 1
        }
        args.append(String(decoding: buffer[start..<index], as: UTF8.self))
        index += 1
    }
    return args
}

// Whether `text` holds `marker` (for example "rave-pkg-start:2026.12.5") not
// followed by a letter, digit or dot, so build 2026.12.5 does not match
// 2026.12.51. A marker that ends in ":" (no build id) matches any build.
func containsMarker(_ text: String, _ marker: String) -> Bool {
    if marker.hasSuffix(":") {
        return text.contains(marker)
    }
    var from = text.startIndex
    while let found = text.range(of: marker, options: .literal, range: from..<text.endIndex) {
        if found.upperBound == text.endIndex {
            return true
        }
        let next = text[found.upperBound]
        if !(next.isLetter || next.isNumber || next == ".") {
            return true
        }
        from = found.upperBound
    }
    return false
}

// Whether the process runs and its command line holds `marker`: a process id
// that another program has taken over does not count
func processHasMarker(_ pid: pid_t, _ marker: String) -> Bool {
    guard processExists(pid), let args = processArguments(pid) else {
        return false
    }
    return args.contains { containsMarker($0, marker) }
}

// A pgrep -f pattern (extended regular expression) for `marker`, with the
// same boundary as containsMarker(); nil for a marker with other characters
// than letters, digits, dots, dashes and colons
func markerPattern(_ marker: String) -> String? {
    var pattern = ""
    for ch in marker {
        if ch == "." {
            pattern += "[.]"
        } else if (ch.isASCII && (ch.isLetter || ch.isNumber)) || ch == "-" || ch == ":" {
            pattern.append(ch)
        } else {
            return nil
        }
    }
    return marker.hasSuffix(":") ? pattern : pattern + "([^0-9A-Za-z.]|$)"
}

// Runs a program on a queue of its own and waits for it there: stdout is
// kept, stderr goes through a temporary file (so neither can fill up while
// the other is read). `done` gets the exit status (127 when it could not
// run), stdout and stderr, on the main thread (onMain()).
func runCommand(_ program: String, _ args: [String], done: @escaping (Int32, String, String) -> Void) {
    DispatchQueue.global(qos: .userInitiated).async {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = args
        process.standardInput = FileHandle.nullDevice
        let out = Pipe()
        process.standardOutput = out
        let errPath = NSTemporaryDirectory() + "/rave-app-\(getpid())-\(UUID().uuidString).err"
        FileManager.default.createFile(atPath: errPath, contents: nil)
        let errHandle = FileHandle(forWritingAtPath: errPath)
        process.standardError = errHandle ?? FileHandle.nullDevice
        defer {
            try? errHandle?.close()
            try? FileManager.default.removeItem(atPath: errPath)
        }
        do {
            try process.run()
        } catch {
            let why = error.localizedDescription
            onMain { done(127, "", why) }
            return
        }
        let output = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let status = process.terminationStatus
        let errors = FileManager.default.contents(atPath: errPath) ?? Data()
        let outText = String(decoding: output, as: UTF8.self)
        let errText = String(decoding: errors, as: UTF8.self)
        onMain { done(status, outText, errText) }
    }
}

// Whether an install or update of build `buildId` runs in this account:
// `pgrep -u <uid> -f rave-pkg-change:<BuildId>` finds a process. False when
// pgrep fails or the build is not known (nothing to wait for then).
func changeRunning(buildId: String, done: @escaping (Bool) -> Void) {
    guard !buildId.isEmpty, let pattern = markerPattern("rave-pkg-change:" + buildId) else {
        done(false)
        return
    }
    runCommand("/usr/bin/pgrep", ["-u", String(getuid()), "-f", pattern]) { status, _, _ in
        done(status == 0)
    }
}

// ---- A session's processes --------------------------------------------------------
//
// The app's own stop of a session (LauncherController.stopSessionsItself())
// takes the processes R's stop_session_processes() takes
// (R/launcher-sessions.R): the session, its descendants, and every process
// group that one of them leads, with the processes in it. RAVE's helpers
// leave a session's work there: forked workers are its children, a
// parallelly PSOCK worker is an orphan in the session's group, and a callr
// job or future.callr worker leads a group of its own (setsid), sometimes with
// orphans in it.

// A process of processSnapshot(): its parent, process group, account
// (effective user id) and start time. The pid and the start time together
// name the process: a pid that another program has taken over since has
// another start time.
struct ProcessEntry {
    let pid: pid_t
    let ppid: pid_t
    let pgid: pid_t
    let uid: uid_t
    let startSeconds: Int
    let startMicroseconds: Int
    // Ended, and not yet reaped by its parent
    let zombie: Bool

    func sameProcess(as other: ProcessEntry) -> Bool {
        return pid == other.pid && startSeconds == other.startSeconds && startMicroseconds == other.startMicroseconds
    }
}

// Every process, by pid, from one sysctl KERN_PROC_ALL call; empty when
// sysctl fails
func processSnapshot() -> [pid_t: ProcessEntry] {
    var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
    let stride = MemoryLayout<kinfo_proc>.stride
    // Processes that start between the size and the read can make the read
    // fail with ENOMEM: ask again
    for _ in 0..<5 {
        var size = 0
        guard sysctl(&name, 4, nil, &size, nil, 0) == 0, size > 0 else {
            return [:]
        }
        size += size / 8 + 16 * stride
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: size / stride)
        let read = procs.withUnsafeMutableBytes { buffer in
            sysctl(&name, 4, buffer.baseAddress, &size, nil, 0)
        }
        if read != 0 {
            if errno == ENOMEM {
                continue
            }
            return [:]
        }
        var table: [pid_t: ProcessEntry] = [:]
        for info in procs.prefix(size / stride) {
            let start = info.kp_proc.p_un.__p_starttime
            table[info.kp_proc.p_pid] = ProcessEntry(
                pid: info.kp_proc.p_pid, ppid: info.kp_eproc.e_ppid, pgid: info.kp_eproc.e_pgid,
                uid: info.kp_eproc.e_ucred.cr_uid, startSeconds: Int(start.tv_sec),
                startMicroseconds: Int(start.tv_usec), zombie: Int32(info.kp_proc.p_stat) == SZOMB
            )
        }
        return table
    }
    return [:]
}

// `pid` and its ancestors in `table` (ppid links)
private func processLineage(_ pid: pid_t, in table: [pid_t: ProcessEntry]) -> Set<pid_t> {
    var lineage: Set<pid_t> = []
    var current = pid
    while current > 0 && !lineage.contains(current) {
        lineage.insert(current)
        guard let parent = table[current]?.ppid else {
            break
        }
        current = parent
    }
    return lineage
}

// The pids to stop with session `pid`, from `table`: the session, its
// descendants (ppid links), and the processes of each process group that one
// of them leads (pgid == its pid), until no more join. Only processes of the
// session's account; never `selfPid` (the stopper), its ancestors, or
// launchd. Empty when `table` does not have the session, or when the session
// is the stopper or one of its ancestors.
func sessionProcessSet(_ pid: pid_t, in table: [pid_t: ProcessEntry], selfPid: pid_t = getpid()) -> Set<pid_t> {
    let excluded = processLineage(selfPid, in: table)
    guard pid > 1, let session = table[pid], !excluded.contains(pid) else {
        return []
    }
    var members: Set<pid_t> = [pid]
    var added = true
    while added {
        added = false
        for entry in table.values where entry.pid > 1 && entry.uid == session.uid &&
            !members.contains(entry.pid) && !excluded.contains(entry.pid) &&
            (members.contains(entry.ppid) || members.contains(entry.pgid)) {
            members.insert(entry.pid)
            added = true
        }
    }
    return members
}

// The process groups that processes of `set` lead (pgid == pid), but not the
// group of `selfPid` (the stopper) or of any of its ancestors: a TERM to one
// of these groups never reaches the stopper
func ledGroups(_ set: Set<pid_t>, in table: [pid_t: ProcessEntry], selfPid: pid_t = getpid()) -> Set<pid_t> {
    var own: Set<pid_t> = selfPid == getpid() ? [getpgrp()] : []
    for pid in processLineage(selfPid, in: table) {
        if let group = table[pid]?.pgid {
            own.insert(group)
        }
    }
    return set.filter { table[$0]?.pgid == $0 && !own.contains($0) }
}

// The pids of `pids` that are the same processes in `now` as in `then` (same
// start time) and have not ended (zombies have)
func sameProcesses(_ pids: Set<pid_t>, then: [pid_t: ProcessEntry], now: [pid_t: ProcessEntry]) -> Set<pid_t> {
    return pids.filter { pid in
        guard let before = then[pid], let after = now[pid] else {
            return false
        }
        return before.sameProcess(as: after) && !after.zombie
    }
}

// "1 process", "2 processes"
private func counted(_ n: Int, _ one: String, _ many: String) -> String {
    return "\(n) " + (n == 1 ? one : many)
}

// ---- The sessions ---------------------------------------------------------------

// The session marker without a build id: `rave start` of every build writes
// rave-pkg-start:<BuildId> on its R command line, and containsMarker() takes
// this prefix for a marker of any build. RAVE.app lists, and its shut down
// stops, the sessions of every build of the pkg.
let sessionMarkerPrefix = "rave-pkg-start:"

struct RunningSession {
    let id: String
    let url: URL?
    let pid: pid_t
}

// The sessions that run now, newest first: the Session-*/server.dcf records
// of the logs folder whose process runs with `marker` (sessionMarkerPrefix:
// of any build; rave-pkg-start:<BuildId>: of that build)
func runningSessions(paths: RavePaths, marker: String) -> [RunningSession] {
    guard let names = try? FileManager.default.contentsOfDirectory(atPath: paths.logs) else {
        return []
    }
    var found: [RunningSession] = []
    for name in names.sorted(by: >) where name.hasPrefix("Session-") {
        let record = readDCF(paths.logs + "/" + name + "/server.dcf")
        guard let pid = pid_t(record["Pid"] ?? ""), pid > 0, processHasMarker(pid, marker) else {
            continue
        }
        var id = record["SessionId"] ?? ""
        if id.isEmpty {
            id = "session-" + String(name.dropFirst("Session-".count))
        }
        let address = record["URL"] ?? ""
        found.append(RunningSession(id: id, url: address.isEmpty ? nil : URL(string: address), pid: pid))
    }
    return found
}

// The root of the installation of `rave` (<root>/<build>/bin/rave), as
// bin/rave finds its ROOT_DIR: the path with every link resolved
// (realpath(3): /Applications/rave/current is the build's folder, /var is
// /private/var), less bin/rave and the build's folder. Nil when `rave` does
// not resolve, or when that leaves no root below "/".
func raveRoot(_ rave: String) -> String? {
    guard let resolved = realpath(rave, nil) else {
        return nil
    }
    defer { free(resolved) }
    var root = String(cString: resolved)
    for _ in 0..<3 {
        root = (root as NSString).deletingLastPathComponent
    }
    return root.isEmpty || root == "/" ? nil : root
}

// The sessions of this account that `rave start` of the installation at
// `root` (raveRoot()) started, of any build, that no Session-*/server.dcf
// record names: a session started in Terminal, for example. The same rule as
// R's pkg_session_pids() and unrecorded_session_pids()
// (R/launcher-sessions.R). A hit is a process of `table` (processSnapshot())
// of account `uid` whose command line (`arguments`, KERN_PROCARGS2) holds
// sessionMarkerPrefix and `"<root>/`, the start of the library line that
// `rave start` writes, with each space of `root` as ~+~ (R's front end shows
// the code that way): another installation's sessions never match. The
// sessions are the hits that are not one of `recorded` (the pids of the
// recorded sessions) and none of whose ancestors (ppid links) is another hit
// or one of `recorded`: a worker that a session forks keeps its command line,
// and goes with its session (sessionProcessSet()). In pid order; empty
// without a root.
func unrecordedSessions(root: String?, recorded: [pid_t], in table: [pid_t: ProcessEntry], uid: uid_t = getuid(),
                        arguments: (pid_t) -> [String]? = processArguments) -> [pid_t] {
    guard var root = root else {
        return []
    }
    while root.hasSuffix("/") {
        root.removeLast()
    }
    guard !root.isEmpty else {
        return []
    }
    let needle = "\"" + root.replacingOccurrences(of: " ", with: "~+~") + "/"
    var hits: Set<pid_t> = []
    for entry in table.values where entry.pid > 1 && entry.uid == uid && !entry.zombie {
        guard let line = arguments(entry.pid)?.joined(separator: " "),
              containsMarker(line, sessionMarkerPrefix), line.range(of: needle, options: .literal) != nil else {
            continue
        }
        hits.insert(entry.pid)
    }
    let known = Set(recorded)
    let others = hits.union(known)
    return hits.subtracting(known).filter { pid in
        processLineage(pid, in: table).subtracting([pid]).isDisjoint(with: others)
    }.sorted()
}

// ---- The launcher's log ----------------------------------------------------------

// Launcher/launcher.log as this app writes it: the stdout and stderr of
// every `rave launcher` and `rave session stop --all` it runs, and its own
// notes ("# RAVE.app <time>: ..."). The launcher and the commands it runs
// (`rave --log`) write the same file. Every writer has it open for appending
// (O_APPEND), so lines go in whole, in turn, and none is overwritten. Past
// the limit it is copied to launcher.log.1 and emptied in place, as R's
// rotate_log() does: the file stays, so every handle open on it, this app's
// and its children's included, writes on into it from its new start. What a
// writer adds between the copy and the emptying is lost.
final class ConsoleLog {
    let path: String
    let limit: UInt64
    private(set) var handle: FileHandle?

    init(path: String, limit: UInt64 = 10 * 1024 * 1024) {
        self.path = path
        self.limit = limit
    }

    // Before a launcher starts: rotates the log when it is past the limit
    // (rotateIfFull()), then opens it for appending (openForAppending()).
    // False when it cannot be opened.
    @discardableResult
    func prepare() -> Bool {
        rotateIfFull()
        return openForAppending()
    }

    // Rotates the log when it is past the limit (rotate()). The app calls it
    // before it starts a launcher (prepare()) and, at a shut down, once no
    // install or update runs (shutDown()), as those write into the log
    func rotateIfFull() {
        if size() > limit {
            rotate()
        }
    }

    // Opens the log for appending (made with its folder when missing); a
    // handle already open stays open. False when it cannot be opened.
    @discardableResult
    func openForAppending() -> Bool {
        if handle != nil {
            return true
        }
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                 withIntermediateDirectories: true)
        let fd = open(path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        guard fd >= 0 else {
            return false
        }
        handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        return true
    }

    // Copies the log to <path>.1 (replacing it), then empties it in place
    // (copy and truncate; a rename would leave the open handles writing into
    // <path>.1)
    private func rotate() {
        let older = path + ".1"
        try? FileManager.default.removeItem(atPath: older)
        guard (try? FileManager.default.copyItem(atPath: path, toPath: older)) != nil else {
            return
        }
        _ = truncate(path, 0)
    }

    func size() -> UInt64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        return (attributes?[.size] as? NSNumber)?.uint64Value ?? 0
    }

    // One line of the app's own, "# RAVE.app <time>: <text>"
    func note(_ text: String) {
        guard let handle = handle else {
            return
        }
        let line = "# RAVE.app \(isoNow()): \(text)\n"
        try? handle.write(contentsOf: Data(line.utf8))
    }

    // The bytes from `offset` on (at most `max`), or nothing
    func read(from offset: UInt64, max: Int = 1 << 20) -> Data {
        guard let reader = FileHandle(forReadingAtPath: path) else {
            return Data()
        }
        defer { try? reader.close() }
        do {
            try reader.seek(toOffset: offset)
            return try reader.read(upToCount: max) ?? Data()
        } catch {
            return Data()
        }
    }

    // The last `lines` lines written since `offset` (or of the last 64 KB,
    // when more came since), for a dialog. An offset past the end (the log
    // was emptied since) gives the end of the log as it is now.
    func tail(since offset: UInt64, lines: Int = 40) -> String {
        let end = size()
        let window: UInt64 = 64 * 1024
        let start = offset > end ? 0 : offset
        let from = end > start + window ? end - window : start
        let text = String(decoding: read(from: from, max: Int(window)), as: UTF8.self)
        var all = text.components(separatedBy: "\n")
        if all.last == "" {
            all.removeLast()
        }
        return all.suffix(lines).joined(separator: "\n")
    }
}

// ---- The launcher ----------------------------------------------------------------

// Starts `rave launcher --no-browser` and follows it. `rave` execs into R, so
// the started process is the launcher itself: the app's own, when
// launcher.dcf names its pid once the page answers. A start that reused a
// live launcher prints its URL and ends with 0. That launcher is adopted when
// its process runs in this account with this build's launcher marker
// (rave-pkg-launcher:<BuildId>, which `rave launcher` puts on R's command
// line: for example one that this app started before it crashed or was force
// quit). The app stops an adopted launcher as its own, and starts `rave
// launcher` again when it ends. Any other launcher (one started from an R
// console has no marker) is attached: shown, never signalled, never watched.
final class LauncherController {
    enum Event {
        // The launcher's page answers (first time for this start)
        case ready(URL)
        // The start failed before the page answered: why
        case failed(String)
        // The app's own launcher ended after it was ready (not 75, not
        // stopped by this app): its exit status, or minus the signal
        case ended(Int32)
        // `rave launcher` starts again: the app's own launcher ended with 75
        // after it was ready (`afterUpdate`: an install or update replaced
        // its packages), or an adopted launcher ended (its exit status cannot
        // be known)
        case restarting(afterUpdate: Bool)
    }

    let rave: String
    let paths: RavePaths
    let console: ConsoleLog
    // The build of `rave`, whose launcher marker an adopted launcher has
    let buildId: String
    var onEvent: ((Event) -> Void)?
    // Whether the page at the URL answers; nil asks over HTTP (any status
    // counts). A test driver gives its own.
    var checkPage: ((URL, @escaping (Bool) -> Void) -> Void)?
    var startTimeout: TimeInterval = 180
    var stopTimeout: TimeInterval = 10
    var pollInterval: TimeInterval = 0.5
    // How often an adopted launcher is looked for
    var watchInterval: TimeInterval = 1
    // A shut down: how often it asks whether an install or update still
    // runs, how long `rave session stop --all` may take, and how long the
    // app's own stop of a session waits after TERM before KILL
    var changePollInterval: TimeInterval = 2
    var sessionStopTimeout: TimeInterval = 120
    var sessionKillTimeout: TimeInterval = 10
    // The step of the shut down under way, kept before `status` hears of it
    // (nil before shutDown()): RAVE.app's window, made late, shows it
    private(set) var shutdownStep: ShutdownStep?

    private(set) var process: Process?
    private(set) var url: URL?
    private(set) var ready = false
    // The app stops this launcher, and follows its end: its own or adopted
    private(set) var owned = false
    // The adopted launcher's process id, 0 when there is none
    private(set) var adoptedPid: pid_t = 0
    // A start is under way: its .ready or .failed event has not come yet
    private(set) var starting = false
    private(set) var startOffset: UInt64 = 0
    private var scanOffset: UInt64 = 0
    private var generation = 0
    private var checking = false
    private var stopping = false
    private var deadline = Date()
    private var stopDone: [() -> Void] = []

    init(rave: String, paths: RavePaths, console: ConsoleLog) {
        self.rave = rave
        self.paths = paths
        self.console = console
        self.buildId = raveBuildId(rave)
    }

    var adopted: Bool {
        return adoptedPid > 0
    }

    // How many sessions run now, for RAVE.app's close and Quit: the recorded
    // ones (runningSessions(), of any build) and this account's sessions of
    // the installation of `rave` that no record names (unrecordedSessions():
    // `rave start` in Terminal, for example), not their forked workers
    func runningSessionCount() -> Int {
        let recorded = runningSessions(paths: paths, marker: sessionMarkerPrefix)
        return recorded.count + unrecordedSessions(root: raveRoot(rave), recorded: recorded.map { $0.pid },
                                                   in: processSnapshot()).count
    }

    // Whether `pid` is a launcher of this account and build: it runs as this
    // user and its command line has rave-pkg-launcher:<BuildId>. Asked again
    // before every signal to an adopted launcher, so a process id that
    // another program has taken over is never signalled.
    func isOurLauncher(_ pid: pid_t) -> Bool {
        guard pid > 0, !buildId.isEmpty, processUid(pid) == getuid() else {
            return false
        }
        return processHasMarker(pid, "rave-pkg-launcher:" + buildId)
    }

    // No proxy, no cache: the launcher is on this Mac
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForRequest = 3
        config.timeoutIntervalForResource = 5
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    // Whether the page at `url` answers HTTP (any status), on the main thread
    // (onMain())
    private func check(_ url: URL, _ done: @escaping (Bool) -> Void) {
        if let custom = checkPage {
            custom(url, done)
            return
        }
        session.dataTask(with: URLRequest(url: url)) { _, response, _ in
            let answered = response is HTTPURLResponse
            onMain { done(answered) }
        }.resume()
    }

    // Whether the launcher this app runs or adopted runs, and its page
    // answered
    var serving: Bool {
        guard ready && owned else {
            return false
        }
        return adopted ? isOurLauncher(adoptedPid) : (process?.isRunning ?? false)
    }

    // Whether the URL has the launcher's scheme, host and port
    func isLauncherOrigin(_ other: URL) -> Bool {
        guard let url = url else {
            return false
        }
        func port(_ u: URL) -> Int {
            if let p = u.port {
                return p
            }
            return (u.scheme ?? "").lowercased() == "https" ? 443 : 80
        }
        return (url.scheme ?? "").lowercased() == (other.scheme ?? "").lowercased() &&
            (url.host ?? "").lowercased() == (other.host ?? "").lowercased() &&
            port(url) == port(other)
    }

    // Starts `rave launcher --no-browser`, its output appended to launcher.log
    // (rotated first). While a start is under way, this does nothing more:
    // its .ready or .failed event comes.
    func start() {
        if starting {
            return
        }
        starting = true
        launch()
    }

    // A launcher of this app (its own or adopted) that still runs (a hung
    // one, after Try Again) is stopped first, so none is left behind
    // untracked; a stop() meanwhile drops the start
    private func launch() {
        let stillRuns = adopted ? isOurLauncher(adoptedPid) : ((process?.isRunning ?? false) && !(ready && !owned))
        if stillRuns {
            halt { [weak self] in
                if let self = self, self.starting {
                    self.launch()
                }
            }
            return
        }
        generation += 1
        let gen = generation
        url = nil
        ready = false
        owned = false
        adoptedPid = 0
        checking = false
        stopping = false
        process = nil
        guard FileManager.default.isExecutableFile(atPath: rave) else {
            fail("RAVE is not installed: \(rave) is missing. Run the RAVE installer again.")
            return
        }
        console.prepare()
        startOffset = console.size()
        scanOffset = startOffset
        console.note("starting \(rave) launcher --no-browser --exit-on-restart")
        let started = Process()
        started.executableURL = URL(fileURLWithPath: rave)
        started.arguments = ["launcher", "--no-browser", "--exit-on-restart"]
        started.standardInput = FileHandle.nullDevice
        started.standardOutput = console.handle ?? FileHandle.nullDevice
        started.standardError = console.handle ?? FileHandle.nullDevice
        started.terminationHandler = { [weak self] ended in
            let status = ended.terminationStatus
            let signaled = ended.terminationReason == .uncaughtSignal
            onMain {
                self?.processEnded(ended, status: status, signaled: signaled)
            }
        }
        do {
            try started.run()
        } catch {
            console.note("could not run \(rave): \(error.localizedDescription)")
            fail("Could not run \(rave): \(error.localizedDescription)")
            return
        }
        process = started
        console.note("rave launcher runs as process \(started.processIdentifier)")
        deadline = Date().addingTimeInterval(startTimeout)
        poll(gen)
    }

    // The start failed: no more polling, and the event
    private func fail(_ why: String) {
        generation += 1
        starting = false
        onEvent?(.failed(why))
    }

    // Stops this app's launcher, its own or adopted: SIGINT (the launcher
    // removes launcher.dcf and ends with 0), KILL after stopTimeout. A
    // launcher that was only attached is not stopped. `done` runs once
    // nothing of it runs. A start under way is dropped.
    func stop(_ done: @escaping () -> Void) {
        starting = false
        halt(done)
    }

    private func halt(_ done: @escaping () -> Void) {
        generation += 1
        stopping = true
        if adopted {
            stopAdopted(done)
            return
        }
        guard let running = process, running.isRunning else {
            done()
            return
        }
        // A start that reused a live launcher ends by itself
        if ready && !owned {
            done()
            return
        }
        stopDone.append(done)
        if stopDone.count > 1 {
            return
        }
        let pid = running.processIdentifier
        console.note("stopping the launcher (process \(pid)): SIGINT")
        kill(pid, SIGINT)
        mainTimer(after: stopTimeout) { [weak self, weak running] in
            guard let self = self, let running = running, running === self.process, running.isRunning else {
                return
            }
            self.console.note("the launcher (process \(pid)) did not stop within \(Int(self.stopTimeout)) s: KILL")
            kill(pid, SIGKILL)
        }
    }

    // Stops the adopted launcher as the app's own: SIGINT, KILL after
    // stopTimeout, each sent only while its process still is a launcher of
    // this account and build (isOurLauncher()). It is not the app's child, so
    // its end is looked for (every 0.2 s at most); `done` once it is gone, or
    // once a KILL has had stopTimeout more.
    private func stopAdopted(_ done: @escaping () -> Void) {
        stopDone.append(done)
        if stopDone.count > 1 {
            return
        }
        let pid = adoptedPid
        if isOurLauncher(pid) {
            console.note("stopping the adopted launcher (process \(pid)): SIGINT")
            kill(pid, SIGINT)
        }
        let killAt = Date().addingTimeInterval(stopTimeout)
        var killed = false
        func finish(_ why: String) {
            console.note(why)
            let waiting = stopDone
            stopDone = []
            waiting.forEach { $0() }
        }
        func wait() {
            if !isOurLauncher(pid) {
                finish("the adopted launcher (process \(pid)) has ended")
                return
            }
            if !killed && Date() >= killAt {
                killed = true
                console.note("the adopted launcher (process \(pid)) did not stop within \(Int(stopTimeout)) s: KILL")
                kill(pid, SIGKILL)
            } else if killed && Date() >= killAt.addingTimeInterval(stopTimeout) {
                finish("the adopted launcher (process \(pid)) still runs after KILL: giving up")
                return
            }
            mainTimer(after: min(pollInterval, 0.2)) {
                wait()
            }
        }
        wait()
    }

    // The launcher's URL: the "URL: " line it printed since it started, or
    // launcher.dcf when that names the started process, with an address that
    // isLauncherAddress() takes (launcher.log has other writers). A log
    // shorter than where the last look ended was emptied since (rotated past
    // its limit): all it has came after, so it is read from its start.
    private func findURL() -> URL? {
        if console.size() < scanOffset {
            scanOffset = 0
        }
        let data = console.read(from: scanOffset)
        if let lastNewline = data.lastIndex(of: 0x0A) {
            let complete = data[data.startIndex...lastNewline]
            scanOffset += UInt64(complete.count)
            let text = String(decoding: complete, as: UTF8.self)
            for line in text.components(separatedBy: "\n") where line.hasPrefix("URL: ") {
                let address = line.dropFirst("URL: ".count).trimmingCharacters(in: .whitespaces)
                if let found = URL(string: address), isLauncherAddress(found) {
                    return found
                }
            }
        }
        if let pid = process?.processIdentifier {
            let record = readDCF(paths.launcherRecord)
            if record["Pid"] == String(pid), let address = record["URL"], let found = URL(string: address),
               isLauncherAddress(found) {
                return found
            }
        }
        return nil
    }

    // Whether `url` can be the launcher's address: one on this Mac
    // (127.0.0.1, localhost or ::1). launcher.log has other writers (every
    // command the launcher runs), so a "URL: " line of theirs for another
    // host is not taken for the launcher's.
    func isLauncherAddress(_ url: URL) -> Bool {
        guard url.scheme != nil, let host = url.host else {
            return false
        }
        let bare = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return bare == "127.0.0.1" || bare == "localhost" || bare == "::1"
    }

    private func poll(_ gen: Int) {
        guard gen == generation, !ready else {
            return
        }
        if url == nil {
            url = findURL()
        }
        if let address = url, !checking {
            checking = true
            check(address) { [weak self] answered in
                guard let self = self, gen == self.generation else {
                    return
                }
                self.checking = false
                if answered && !self.ready {
                    self.becameReady()
                }
            }
        }
        if Date() > deadline {
            timedOut()
            return
        }
        mainTimer(after: pollInterval) { [weak self] in
            self?.poll(gen)
        }
    }

    private func becameReady() {
        guard let address = url else {
            return
        }
        ready = true
        starting = false
        let record = readDCF(paths.launcherRecord)
        let child = process?.processIdentifier ?? 0
        let recordPort = Int(record["Port"] ?? "") ?? URL(string: record["URL"] ?? "")?.port
        if child > 0, record["Pid"] == String(child), process?.isRunning ?? false {
            owned = true
            adoptedPid = 0
            console.note("the launcher (process \(child)) answers at \(address.absoluteString)")
        } else if let other = pid_t(record["Pid"] ?? ""), other != child, recordPort == address.port,
                  isOurLauncher(other) {
            owned = true
            adoptedPid = other
            console.note("adopted the launcher that runs already (process \(other)) at \(address.absoluteString): "
                + "this app stops it, and starts rave launcher again when it ends")
            watch(generation)
        } else {
            owned = false
            adoptedPid = 0
            console.note("a launcher that runs already answers at \(address.absoluteString); this app does not stop it")
        }
        onEvent?(.ready(address))
    }

    // While a launcher is adopted, every watchInterval: once its process has
    // gone (or runs another program), `rave launcher` starts again, as after
    // exit status 75. A failure of that start is a .failed event, as any.
    private func watch(_ gen: Int) {
        mainTimer(after: watchInterval) { [weak self] in
            guard let self = self, gen == self.generation, self.adopted, !self.stopping else {
                return
            }
            let pid = self.adoptedPid
            if self.isOurLauncher(pid) {
                self.watch(gen)
                return
            }
            self.console.note("the adopted launcher (process \(pid)) has ended: starting rave launcher again")
            self.adoptedPid = 0
            self.owned = false
            self.onEvent?(.restarting(afterUpdate: false))
            self.start()
        }
    }

    // No answer in time: the started process (still this app's, as it is
    // not ready) is stopped
    private func timedOut() {
        let minutes = Int(startTimeout / 60)
        console.note("the launcher did not answer within \(Int(startTimeout)) s")
        if let running = process, running.isRunning {
            halt {}
        }
        fail("The RAVE launcher did not start within \(minutes) minutes.")
    }

    private func processEnded(_ ended: Process, status: Int32, signaled: Bool) {
        guard ended === process else {
            return
        }
        let how = signaled ? "signal \(status)" : "exit status \(status)"
        console.note("rave launcher (process \(ended.processIdentifier)) ended with \(how)")
        // The start that found the adopted launcher has done its part; that
        // launcher's own end is watched (watch()), and stopAdopted() follows
        // its stop
        if adopted {
            return
        }
        if stopping {
            let waiting = stopDone
            stopDone = []
            waiting.forEach { $0() }
            return
        }
        if !ready {
            if !signaled && status == 0 {
                if url == nil {
                    url = findURL()
                }
                // It reused a live launcher: the polling waits for its page
                if url != nil {
                    return
                }
                fail("rave launcher ended without starting the launcher.")
                return
            }
            fail("The RAVE launcher stopped before it was ready (\(how)).")
            return
        }
        guard owned else {
            return
        }
        owned = false
        if !signaled && status == 75 {
            console.note("the launcher asked for a restart (exit status 75): starting it again")
            onEvent?(.restarting(afterUpdate: true))
            start()
            return
        }
        onEvent?(.ended(signaled ? -status : status))
    }

    // ---- Shutting down ----------------------------------------------------------

    // Shuts RAVE down, in this order:
    // 1. waits while an install or update of this build runs (`pgrep -u <uid>
    //    -f rave-pkg-change:<BuildId>`, every changePollInterval);
    // 2. rotates launcher.log when it is past its limit (rotateIfFull()): not
    //    before, as the install or update writes into it;
    // 3. with `stopSessions`, runs `rave session stop --all` (the sessions
    //    recorded in the account, of any build, and those this installation
    //    started without a record), its output in launcher.log, for
    //    sessionStopTimeout at most; when it fails,
    //    runs longer or cannot run, the app stops the sessions itself
    //    (stopSessionsItself());
    // 4. stops the launcher (stop(): the app's own or adopted, never an
    //    attached one).
    // `status` gets each step as it begins (.waitingForChanges only when a
    // change runs), and shutdownStep keeps it; `done` comes once the launcher
    // is stopped. With nothing to wait for, run or stop, `done` comes before
    // this returns.
    func shutDown(stopSessions: Bool, status: @escaping (ShutdownStep) -> Void, done: @escaping () -> Void) {
        console.openForAppending()
        console.note("shutting down" + (stopSessions ? ", sessions included" : ""))
        let begin: (ShutdownStep) -> Void = { [weak self] step in
            self?.shutdownStep = step
            status(step)
        }
        waitForChanges(begin) { [weak self] in
            guard let self = self else {
                done()
                return
            }
            self.console.rotateIfFull()
            self.stopAllSessions(stopSessions, begin) {
                begin(.stoppingLauncher)
                self.stop(done)
            }
        }
    }

    // `done` once no install or update of this build runs
    private func waitForChanges(_ status: @escaping (ShutdownStep) -> Void, _ done: @escaping () -> Void) {
        var told = false
        func ask() {
            changeRunning(buildId: buildId) { [weak self] running in
                guard let self = self, running else {
                    done()
                    return
                }
                if !told {
                    told = true
                    self.console.note("an install or update of RAVE runs: waiting for it to finish")
                    status(.waitingForChanges)
                }
                mainTimer(after: self.changePollInterval) {
                    ask()
                }
            }
        }
        ask()
    }

    // `rave session stop --all` (when `stop`), its output in launcher.log;
    // `done` when it has ended with 0. When it ends otherwise, runs past
    // sessionStopTimeout (it is left to end by itself), or cannot run (`rave`
    // is missing), the app stops the sessions itself (stopSessionsItself()).
    private func stopAllSessions(_ stop: Bool, _ status: @escaping (ShutdownStep) -> Void,
                                 _ done: @escaping () -> Void) {
        guard stop else {
            done()
            return
        }
        guard FileManager.default.isExecutableFile(atPath: rave) else {
            stopSessionsItself("\(rave) is missing", announced: false, status, done)
            return
        }
        status(.stoppingSessions)
        console.note("running \(rave) session stop --all")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: rave)
        process.arguments = ["session", "stop", "--all"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = console.handle ?? FileHandle.nullDevice
        process.standardError = console.handle ?? FileHandle.nullDevice
        var finished = false
        // nil: it stopped them; otherwise why the app stops them itself
        let finish = { [weak self] (failure: String?) in
            if finished {
                return
            }
            finished = true
            guard let failure = failure, let self = self else {
                done()
                return
            }
            self.stopSessionsItself(failure, announced: true, status, done)
        }
        process.terminationHandler = { ended in
            let code = ended.terminationStatus
            let signaled = ended.terminationReason == .uncaughtSignal
            onMain {
                if !signaled && code == 0 {
                    finish(nil)
                } else {
                    finish("rave session stop --all ended with " + (signaled ? "signal \(code)" : "exit status \(code)"))
                }
            }
        }
        do {
            try process.run()
        } catch {
            finish("could not run rave session stop --all: \(error.localizedDescription)")
            return
        }
        mainTimer(after: sessionStopTimeout) { [weak self] in
            finish("rave session stop --all did not end within \(Int(self?.sessionStopTimeout ?? 0)) s")
        }
    }

    // The app's own stop of the sessions, after `rave session stop --all`
    // failed (`why`): the sessions of this account that run, of any build:
    // the recorded ones (runningSessions() with sessionMarkerPrefix, the
    // Session-*/server.dcf records), and the sessions of the installation of
    // `rave` that no record names (unrecordedSessions(): `rave start` in
    // Terminal, for example), named by their pid. One snapshot of the
    // processes (processSnapshot()), taken before any signal, gives the
    // sessions without a record and each session's processes
    // (sessionProcessSet(): the session, its descendants and the process
    // groups they lead; never this app, its ancestors or its group). Each of
    // those processes gets TERM, and so does each of those groups
    // (kill(-group)), which reaches the orphans in it; a launcher.log line for
    // each session says how many. Then the app waits until every session's
    // process has ended or sessionKillTimeout has passed, and sends KILL to
    // each of those processes that still runs: the same process (pid and
    // start time) as in the snapshot, so a pid that another program has taken
    // over is never signalled. `done` once no session's process runs, or once
    // a KILL has had stopTimeout more; before this returns when no session
    // runs. `announced`: status has had .stoppingSessions.
    private func stopSessionsItself(_ why: String, announced: Bool, _ status: @escaping (ShutdownStep) -> Void,
                                    _ done: @escaping () -> Void) {
        let recorded = runningSessions(paths: paths, marker: sessionMarkerPrefix).filter { processUid($0.pid) == getuid() }
        let before = processSnapshot()
        let unrecorded = unrecordedSessions(root: raveRoot(rave), recorded: recorded.map { $0.pid }, in: before)
        // Each session as the launcher.log lines name it, and its pid
        let sessions = recorded.map { (name: "session \($0.id)", pid: $0.pid) } +
            unrecorded.map { (name: "session without a record", pid: $0) }
        console.note("\(why): " + (sessions.isEmpty ? "no session runs" : "this app stops the sessions"))
        guard !sessions.isEmpty else {
            done()
            return
        }
        if !announced {
            status(.stoppingSessions)
        }
        var sets: [pid_t: Set<pid_t>] = [:]
        var groups: [pid_t: Set<pid_t>] = [:]
        for session in sessions {
            let set = sessionProcessSet(session.pid, in: before)
            sets[session.pid] = set
            groups[session.pid] = ledGroups(set, in: before)
        }
        for session in sessions {
            let set = sets[session.pid] ?? []
            let led = groups[session.pid] ?? []
            console.note("stopping \(session.name) (process \(session.pid)): TERM to " +
                         counted(set.count, "process", "processes") + " and " +
                         counted(led.count, "process group", "process groups"))
            for pid in set {
                kill(pid, SIGTERM)
            }
            for group in led {
                kill(-group, SIGTERM)
            }
        }
        let killAt = Date().addingTimeInterval(sessionKillTimeout)
        var killedAt: Date?
        func wait() {
            // A fresh snapshot each time: a session counts while its pid is
            // the same process as in the first snapshot
            let now = processSnapshot()
            let left = sessions.filter { !sameProcesses([$0.pid], then: before, now: now).isEmpty }
            if killedAt == nil && (left.isEmpty || Date() >= killAt) {
                killedAt = Date()
                for session in sessions {
                    let still = sameProcesses(sets[session.pid] ?? [], then: before, now: now)
                    guard !still.isEmpty else {
                        continue
                    }
                    let what = left.contains { $0.pid == session.pid } ?
                        "did not stop within \(Int(sessionKillTimeout)) s" : "has stopped"
                    console.note("\(session.name) (process \(session.pid)) \(what): KILL to " +
                                 counted(still.count, "process", "processes") + " that still ran")
                    for pid in still {
                        kill(pid, SIGKILL)
                    }
                }
            }
            if left.isEmpty {
                done()
                return
            }
            if let killed = killedAt, Date() >= killed.addingTimeInterval(stopTimeout) {
                console.note("a session still runs after KILL: giving up")
                done()
                return
            }
            mainTimer(after: 0.2) {
                wait()
            }
        }
        wait()
    }
}

// The steps of a shut down, as LauncherController.shutDown() reports them
enum ShutdownStep {
    // An install or update of the build runs: the shut down waits for it
    case waitingForChanges
    // `rave session stop --all` runs
    case stoppingSessions
    // The launcher stops
    case stoppingLauncher
}
