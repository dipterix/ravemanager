// The headless driver of installer/macos/app/Launcher.swift, RAVE.app's
// launcher logic without its window. test-build.R compiles it with
// Launcher.swift (swiftc -parse-as-library) and runs it with:
// - HARNESS_DIR, a scratch folder with root/r9.9/bin/rave (stand-in-rave.sh),
//   root/r9.9/BUILD (BuildId 2099.01.1) and root/current linking to r9.9;
// - HOME, a scratch home (RavePaths follows HOME, as R does).
// No network: the launcher's page check is a file test ($HARNESS_DIR/ready).
// Every process it starts has the harness path on its command line, so the
// test can find whatever a failed run left behind.
// It prints "ok   <what>" or "FAIL <what>" for each check, then
// "<n> checks, <m> failures", and ends with 1 when a check failed.

import Darwin
import Foundation

let harness = ProcessInfo.processInfo.environment["HARNESS_DIR"] ?? ""
let rave = harness + "/root/current/bin/rave"
// The harness folder with every link resolved (/var is /private/var), as
// bin/rave's ROOT_DIR has it
let resolvedHarness: String = {
    guard let resolved = realpath(harness, nil) else {
        return harness
    }
    defer { free(resolved) }
    return String(cString: resolved)
}()
let paths = RavePaths.current()
var failures = 0
var checks = 0
// Every process the driver started itself, stopped at the end
var spawned: [Process] = []

func expect(_ ok: Bool, _ what: String) {
    checks += 1
    if ok {
        print("ok   \(what)")
    } else {
        failures += 1
        print("FAIL \(what)")
    }
}

// Runs the main run loop (default mode) until `condition` or `timeout`
func spin(until condition: () -> Bool, timeout: TimeInterval) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while !condition() && Date() < end {
        _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
    }
    return condition()
}

func setMode(_ mode: String) {
    try? mode.write(toFile: harness + "/mode", atomically: true, encoding: .utf8)
    for name in ["count", "ready", "calls", "stop-mode", "session-signals", "member.pid",
                 "tree-orphan.pid", "tree-job.pid", "tree-job-orphan.pid"] {
        try? FileManager.default.removeItem(atPath: harness + "/" + name)
    }
    try? FileManager.default.removeItem(atPath: paths.launcherRecord)
}

func readHarness(_ name: String) -> String {
    return (try? String(contentsOfFile: harness + "/" + name, encoding: .utf8)) ?? ""
}

// bash with `args`, the harness path last on its command line
func spawn(_ args: [String]) -> Process {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/bash")
    p.arguments = args + [harness]
    try! p.run()
    spawned.append(p)
    return p
}

// launcher.dcf naming another process as the live launcher
func writeLauncherRecord(pid: pid_t, port: Int) {
    try? FileManager.default.createDirectory(atPath: paths.launcherLogs, withIntermediateDirectories: true)
    try? "Pid: \(pid)\nPort: \(port)\nURL: http://127.0.0.1:\(port)/\nBuild: 2099.01.1\n"
        .write(toFile: paths.launcherRecord, atomically: true, encoding: .utf8)
}

final class Recorder {
    var events: [String] = []
    var urls: [URL] = []
}

func makeController(_ recorder: Recorder) -> LauncherController {
    let console = ConsoleLog(path: paths.launcherLog)
    let launcher = LauncherController(rave: rave, paths: paths, console: console)
    launcher.pollInterval = 0.1
    launcher.stopTimeout = 2
    launcher.checkPage = { _, done in
        done(FileManager.default.fileExists(atPath: harness + "/ready"))
    }
    launcher.onEvent = { event in
        switch event {
        case .ready(let url):
            recorder.events.append("ready")
            recorder.urls.append(url)
        case .failed(let why):
            recorder.events.append("failed: " + why)
        case .ended(let status):
            recorder.events.append("ended \(status)")
        case .restarting:
            recorder.events.append("restarting")
        }
    }
    return launcher
}

// ---- helpers ------------------------------------------------------------------

func checkHelpers() {
    expect(containsMarker("x\n# rave-pkg-start:2099.01.1\nsource()", "rave-pkg-start:2099.01.1"), "marker followed by a newline")
    expect(containsMarker("rave-pkg-start:2099.01.1", "rave-pkg-start:2099.01.1"), "marker at the end")
    expect(containsMarker(".libPaths(x)~n~#~+~rave-pkg-start:2099.01.1~n~.rave_warn", "rave-pkg-start:2099.01.1"),
           "marker in R's -e argument (~n~ for newlines)")
    expect(!containsMarker("#~+~rave-pkg-start:2099.01.10~n~", "rave-pkg-start:2099.01.1"), "R's argument of build .10 is not build .1")
    expect(!containsMarker("rave-pkg-start:2099.01.11", "rave-pkg-start:2099.01.1"), "marker of build .11 is not build .1")
    expect(containsMarker("a rave-pkg-start:2099.01.11 b rave-pkg-start:2099.01.1 c", "rave-pkg-start:2099.01.1"),
           "second occurrence found")
    expect(containsMarker("rave-pkg-start:2099.01.11", "rave-pkg-start:"), "marker without build id matches any")
    expect(markerPattern("rave-pkg-change:2099.01.1") == "rave-pkg-change:2099[.]01[.]1([^0-9A-Za-z.]|$)", "pgrep pattern")
    expect(markerPattern("rave-pkg-change:2099 01") == nil, "pgrep pattern refuses a space")
    for value in ["plain", "a\"b\\c", "line\nbreak\ttab", "</script><script>alert(1)</script>",
                  "caf\u{E9} \u{2028}x", "'single'"] {
        let literal = jsonString(value)
        let parsed = (try? JSONSerialization.jsonObject(with: Data(("[" + literal + "]").utf8))) as? [String]
        // The literal itself, ASCII-escaped for this log
        let shown = literal.unicodeScalars.map { $0.isASCII ? String($0) : String(format: "<U+%04X>", $0.value) }.joined()
        expect(parsed == [value] && literal.hasPrefix("\"") && literal.hasSuffix("\""), "jsonString round trip: \(shown)")
    }
    expect(raveBuildId(rave) == "2099.01.1", "build id through the current link: \(raveBuildId(rave))")
    expect(raveBuildId(harness + "/nowhere/bin/rave") == "", "no build: empty id")
    let dcfPath = harness + "/test.dcf"
    try! "# comment\r\nPid: 123\r\nURL: http://127.0.0.1:1/\nLong: first\n  second\n\nOther: record\n"
        .write(toFile: dcfPath, atomically: true, encoding: .utf8)
    let dcf = readDCF(dcfPath)
    expect(dcf["Pid"] == "123" && dcf["URL"] == "http://127.0.0.1:1/" && dcf["Long"] == "first\nsecond" && dcf["Other"] == nil,
           "readDCF: \(dcf)")
    expect(readDCF(harness + "/missing.dcf").isEmpty, "readDCF of a missing file")
    let now = isoNow()
    expect(now.range(of: "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}[+-][0-9]{2}:[0-9]{2}$",
                      options: .regularExpression) != nil, "isoNow: \(now)")
    let own = processArguments(getpid()) ?? []
    expect(own.first?.hasSuffix("/launcher-driver") ?? false, "own arguments: \(own)")
    expect(paths.home == ProcessInfo.processInfo.environment["HOME"], "HOME decides: \(paths.home)")
    checkProcessSets()
}

// A process of a hand-made table: started at second `start` (its pid unless given)
func fakeProcess(_ pid: pid_t, _ ppid: pid_t, _ pgid: pid_t, _ uid: uid_t, start: Int = 0) -> ProcessEntry {
    return ProcessEntry(pid: pid, ppid: ppid, pgid: pgid, uid: uid, startSeconds: start == 0 ? Int(pid) : start,
                        startMicroseconds: 0, zombie: false)
}

func fakeTable(_ entries: [ProcessEntry]) -> [pid_t: ProcessEntry] {
    var result: [pid_t: ProcessEntry] = [:]
    for one in entries {
        result[one.pid] = one
    }
    return result
}

// processSnapshot(), sessionProcessSet(), ledGroups() and sameProcesses(),
// with the cases of R's session_process_set() tests
// (tests/testthat/test-launcher-sessions.R)
func checkProcessSets() {
    let snapshot = processSnapshot()
    let me = snapshot[getpid()]
    expect(me?.ppid == getppid() && me?.pgid == getpgrp() && me?.uid == getuid() && me?.zombie == false,
           "processSnapshot: this process \(String(describing: me))")
    expect(snapshot[1]?.uid == 0 && snapshot.count > 10, "processSnapshot: launchd and the others (\(snapshot.count))")
    expect(sameProcesses([getpid()], then: snapshot, now: processSnapshot()) == [getpid()],
           "processSnapshot: the same start time each time")
    // A session (100, leading its group) started from a shell (50): forks in
    // its group, a job (110) leading a group of its own with an orphan in it,
    // an orphan in the session's group, and processes that are not the
    // session's (another account's child, the shell's, an orphan of a group
    // whose leader is gone)
    var tree = fakeTable([
        fakeProcess(1, 0, 1, 0), fakeProcess(50, 1, 50, 501), fakeProcess(100, 50, 100, 501),
        fakeProcess(101, 100, 100, 501), fakeProcess(102, 101, 100, 501), fakeProcess(110, 100, 110, 501),
        fakeProcess(111, 110, 110, 501), fakeProcess(112, 1, 110, 501), fakeProcess(120, 1, 100, 501),
        fakeProcess(130, 100, 100, 0), fakeProcess(200, 50, 200, 501), fakeProcess(51, 50, 50, 501),
        fakeProcess(300, 1, 250, 501)
    ])
    let set = sessionProcessSet(100, in: tree, selfPid: 9999)
    expect(set == [100, 101, 102, 110, 111, 112, 120], "sessionProcessSet: the session, its descendants and groups \(set.sorted())")
    expect(ledGroups(set, in: tree, selfPid: 9999) == [100, 110], "ledGroups: the session's and the job's")
    expect(sessionProcessSet(99, in: tree, selfPid: 9999).isEmpty && sessionProcessSet(1, in: tree, selfPid: 9999).isEmpty &&
           sessionProcessSet(0, in: tree, selfPid: 9999).isEmpty, "sessionProcessSet: nothing for an unknown pid or launchd")
    let shared = fakeTable([
        fakeProcess(1, 0, 1, 0), fakeProcess(50, 1, 50, 501), fakeProcess(51, 50, 50, 501),
        fakeProcess(100, 50, 50, 501), fakeProcess(101, 100, 50, 501), fakeProcess(102, 1, 50, 501)
    ])
    let sharedSet = sessionProcessSet(100, in: shared, selfPid: 9999)
    expect(sharedSet == [100, 101] && ledGroups(sharedSet, in: shared, selfPid: 9999).isEmpty,
           "sessionProcessSet: a session in another's group takes only its own processes \(sharedSet.sorted())")
    // The stopper (400 or 402) and its ancestors are never taken; nor is the
    // stopper's own group signalled
    for one in [fakeProcess(400, 1, 100, 501), fakeProcess(401, 1, 100, 501), fakeProcess(402, 401, 402, 501)] {
        tree[one.pid] = one
    }
    let from400 = sessionProcessSet(100, in: tree, selfPid: 400)
    expect(from400 == [100, 101, 102, 110, 111, 112, 120, 401, 402] && ledGroups(from400, in: tree, selfPid: 400) == [110, 402],
           "sessionProcessSet: not the stopper, nor its group \(from400.sorted())")
    let from402 = sessionProcessSet(100, in: tree, selfPid: 402)
    expect(from402 == [100, 101, 102, 110, 111, 112, 120, 400], "sessionProcessSet: not the stopper's parent \(from402.sorted())")
    expect(sessionProcessSet(100, in: tree, selfPid: 111).isEmpty && sessionProcessSet(100, in: tree, selfPid: 100).isEmpty,
           "sessionProcessSet: nothing when the session is the stopper or its ancestor")
    var later = tree
    later[102] = nil
    later[101] = fakeProcess(101, 1, 101, 501, start: 99_999)
    expect(sameProcesses([100, 101, 102, 103], then: tree, now: later) == [100],
           "sameProcesses: not a pid that ended, nor one another program has taken over")
    checkUnrecordedScan()
}

// unrecordedSessions() and raveRoot(), with the cases of R's
// pkg_session_pids() and unrecorded_session_pids() tests
func checkUnrecordedScan() {
    let root = "/Applications/my rave"
    // R's arguments for the code of `rave start` under `root`, as R's front
    // end shows them: the library line (a space as ~+~), then the marker
    func code(_ root: String, _ marker: String = "rave-pkg-start:2026.12.0") -> [String] {
        return ["/R/bin/exec/R", "--no-echo", "-e", ".libPaths(c(\"" + root.replacingOccurrences(of: " ", with: "~+~") +
                "/r4.6/library\",~+~.libPaths()))~n~#~+~" + marker]
    }
    let table = fakeTable([
        fakeProcess(1, 0, 1, 0), fakeProcess(50, 1, 50, 501),
        fakeProcess(100, 50, 100, 501),   // a session started in Terminal, with no record
        fakeProcess(101, 100, 100, 501),  // a worker it forked
        fakeProcess(102, 101, 100, 501),  // a fork of that worker
        fakeProcess(300, 1, 300, 501),    // a recorded session
        fakeProcess(301, 300, 300, 501),  // a worker it forked
        fakeProcess(400, 1, 400, 501),    // another session with no record, of another build
        fakeProcess(500, 1, 500, 501),    // a session of another root
        fakeProcess(600, 1, 600, 0),      // another account's
        fakeProcess(700, 1, 700, 501),    // a launcher: not a session's marker
        fakeProcess(800, 1, 800, 501)     // its arguments cannot be read
    ])
    let arguments: [pid_t: [String]] = [
        100: code(root), 101: code(root), 102: code(root), 300: code(root), 301: code(root),
        400: code(root, "rave-pkg-start:2025.06.1"), 500: code(root + "-old"), 600: code(root),
        700: code(root, "rave-pkg-launcher:2026.12.0")
    ]
    let read: (pid_t) -> [String]? = { arguments[$0] }
    let found = unrecordedSessions(root: root, recorded: [300], in: table, uid: 501, arguments: read)
    expect(found == [100, 400], "unrecordedSessions: the sessions no record names, not their forked workers \(found)")
    let unrecorded = unrecordedSessions(root: root + "/", recorded: [], in: table, uid: 501, arguments: read)
    expect(unrecorded == [100, 300, 400], "unrecordedSessions: without its record, that session too, not its worker \(unrecorded)")
    expect(unrecordedSessions(root: nil, recorded: [], in: table, uid: 501, arguments: read).isEmpty &&
           unrecordedSessions(root: "/", recorded: [], in: table, uid: 501, arguments: read).isEmpty,
           "unrecordedSessions: none without a root")
    expect(unrecordedSessions(root: root, recorded: [], in: table, uid: 0, arguments: read) == [600],
           "unrecordedSessions: the account's processes only")
    // bin/rave's ROOT_DIR: <root>/<build>/bin/rave with every link resolved
    expect(raveRoot(rave) == resolvedHarness + "/root", "raveRoot: \(raveRoot(rave) ?? "nil")")
    expect(raveRoot(harness + "/nowhere/bin/rave") == nil, "raveRoot: none for a missing rave")
}

// ---- the launcher's log and its rotation -------------------------------------------

// Appends `data` to `path` through a handle of its own
func appendBytes(_ data: Data, to path: String) {
    guard let handle = FileHandle(forWritingAtPath: path) else {
        return
    }
    _ = try? handle.seekToEnd()
    try? handle.write(contentsOf: data)
    try? handle.close()
}

func checkConsole() {
    let fm = FileManager.default
    // The app writes the launcher's one log, as R names it
    expect(paths.launcherLog == paths.home + "/Library/Logs/RAVE/Launcher/launcher.log",
           "the app's log is Launcher/launcher.log: \(paths.launcherLog)")
    try? fm.createDirectory(atPath: paths.launcherLogs, withIntermediateDirectories: true)
    try? fm.removeItem(atPath: paths.launcherLog)
    try? fm.removeItem(atPath: paths.launcherLog + ".1")
    let log = ConsoleLog(path: paths.launcherLog)
    expect(log.prepare(), "launcher.log opens")
    log.note("first")
    let small = log.size()
    expect(String(decoding: log.read(from: 0), as: UTF8.self).hasPrefix("# RAVE.app "), "a note line")
    log.prepare()
    expect(small > 0 && log.size() == small && !fm.fileExists(atPath: paths.launcherLog + ".1"),
           "a small launcher.log is kept")

    // R, the commands and this app write launcher.log through handles of
    // their own, opened for appending: one of another writer, opened before
    // the rotation, and the app's
    let other = open(paths.launcherLog, O_WRONLY | O_APPEND)
    appendBytes(Data(repeating: 0x41, count: 10 * 1024 * 1024), to: paths.launcherLog)
    let old = fm.contents(atPath: paths.launcherLog) ?? Data()
    expect(log.prepare(), "launcher.log past 10 MB opens")
    expect(log.size() == 0, "past 10 MB, launcher.log is emptied in place (size \(log.size()))")
    expect(fm.contents(atPath: paths.launcherLog + ".1") == old, "launcher.log.1 has the old bytes")
    log.note("after")
    let line = "a line of another writer\n"
    _ = line.withCString { write(other, $0, strlen($0)) }
    close(other)
    let text = String(decoding: log.read(from: 0), as: UTF8.self)
    expect(text.hasPrefix("# RAVE.app ") && text.contains(": after\n") && text.hasSuffix(line),
           "handles opened before the rotation write into launcher.log: \(text)")
    expect(fm.contents(atPath: paths.launcherLog + ".1") == old, "nothing more goes into launcher.log.1")

    // A reader whose offset is past the end (launcher.log was emptied since
    // it looked): the end of the file as it is now
    expect(log.tail(since: UInt64(old.count)) == text.trimmingCharacters(in: .newlines),
           "tail past the end: the end of launcher.log now")
    expect(log.tail(since: UInt64(old.count), lines: 1) == "a line of another writer",
           "tail past the end: its last line")
}

// ---- the launcher's address --------------------------------------------------------

// Which addresses of "URL: " lines the app takes for the launcher's:
// launcher.log has other writers (every command the launcher runs), so only
// one with a loopback host (127.0.0.1, localhost or ::1)
func checkLauncherAddress() {
    let launcher = makeController(Recorder())
    for address in ["http://127.0.0.1:45695/", "http://localhost:45695/", "http://LOCALHOST:45695/apps",
                    "http://[::1]:45695/", "http://127.0.0.1/"] {
        expect(launcher.isLauncherAddress(URL(string: address)!), "the launcher's address can be \(address)")
    }
    for address in ["http://rave-decoy.example:45695/", "http://10.0.0.5:45695/", "http://127.0.0.2:45695/",
                    "http://0.0.0.0:45695/", "http://127.0.0.1@rave-decoy.example:45695/", "file:///tmp/x"] {
        expect(!launcher.isLauncherAddress(URL(string: address)!), "the launcher's address is never \(address)")
    }
}

// Whether launcher.log, since the launcher's start, has each of `earlier`
// before `later`: a start whose decoys came after the launcher's own line
// would test nothing
func comesBefore(_ earlier: [String], _ later: String, in launcher: LauncherController) -> Bool {
    let logged = String(decoding: launcher.console.read(from: launcher.startOffset), as: UTF8.self)
    guard let own = logged.range(of: later) else {
        return false
    }
    return earlier.allSatisfy { line in
        guard let other = logged.range(of: line) else {
            return false
        }
        return other.lowerBound < own.lowerBound
    }
}

// ---- sessions and changes --------------------------------------------------------

func session(_ name: String, _ pid: Int32, _ url: String) {
    let dir = paths.logs + "/" + name
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let id = name.replacingOccurrences(of: "Session-", with: "session-")
    try? "SessionId: \(id)\nStatus: running\nPid: \(pid)\nURL: \(url)\n"
        .write(toFile: dir + "/server.dcf", atomically: true, encoding: .utf8)
}

func checkSessionsAndChanges() {
    let withMarker = spawn(["-c", "sleep 30; true", "rave-pkg-start:2099.01.1"])
    let otherBuild = spawn(["-c", "sleep 30; true", "rave-pkg-start:2099.01.11"])
    let change = spawn(["-c", "sleep 30; true", "x\n# rave-pkg-change:2099.01.1\ny"])
    usleep(300_000)
    session("Session-261215-010000-me-AAAA", withMarker.processIdentifier, "http://127.0.0.1:47001/")
    session("Session-261215-020000-me-BBBB", otherBuild.processIdentifier, "http://127.0.0.1:47002/")
    session("Session-261215-030000-me-CCCC", 999_999, "http://127.0.0.1:47003/")
    session("Session-261215-040000-me-DDDD", getpid(), "")
    let found = runningSessions(paths: paths, marker: "rave-pkg-start:2099.01.1")
    expect(found.map { $0.id } == ["session-261215-010000-me-AAAA"], "running sessions of a build: \(found.map { $0.id })")
    expect(found.first?.url?.absoluteString == "http://127.0.0.1:47001/", "session URL")
    // The prefix, as RAVE.app asks: the sessions of every build, newest first
    let any = runningSessions(paths: paths, marker: "rave-pkg-start:")
    expect(any.map { $0.id } == ["session-261215-020000-me-BBBB", "session-261215-010000-me-AAAA"],
           "running sessions of any build: \(any.map { $0.id })")
    var changing: Bool?
    changeRunning(buildId: "2099.01.1") { changing = $0 }
    _ = spin(until: { changing != nil }, timeout: 10)
    expect(changing == true, "pgrep finds the change of build 2099.01.1")
    changing = nil
    changeRunning(buildId: "2099.01") { changing = $0 }
    _ = spin(until: { changing != nil }, timeout: 10)
    expect(changing == false, "pgrep does not take build 2099.01.1 for 2099.01")
    change.terminate()
    change.waitUntilExit()
    changing = nil
    changeRunning(buildId: "2099.01.1") { changing = $0 }
    _ = spin(until: { changing != nil }, timeout: 10)
    expect(changing == false, "no change once it ended")
    withMarker.terminate()
    otherBuild.terminate()
    withMarker.waitUntilExit()
    otherBuild.waitUntilExit()
    expect(runningSessions(paths: paths, marker: "rave-pkg-start:").isEmpty, "no session once they ended")
    for name in ["AAAA", "BBBB", "CCCC", "DDDD"] {
        let folder = (try? FileManager.default.contentsOfDirectory(atPath: paths.logs))?.first { $0.hasSuffix(name) }
        if let folder = folder {
            try? FileManager.default.removeItem(atPath: paths.logs + "/" + folder)
        }
    }

    var command: (Int32, String, String)?
    runCommand("/bin/bash", ["-c", "echo out; echo err >&2; exit 4"]) { command = ($0, $1, $2) }
    _ = spin(until: { command != nil }, timeout: 10)
    expect(command?.0 == 4 && command?.1 == "out\n" && command?.2 == "err\n", "runCommand: \(String(describing: command))")
    command = nil
    runCommand(harness + "/missing-program", []) { command = ($0, $1, $2) }
    _ = spin(until: { command != nil }, timeout: 10)
    expect(command?.0 == 127, "runCommand of a missing program")
}

// ---- the launcher ----------------------------------------------------------------

func checkLauncher() {
    do {
        setMode("owned")
        let r = Recorder()
        let launcher = makeController(r)
        launcher.start()
        expect(spin(until: { r.events == ["ready"] }, timeout: 15), "owned: ready \(r.events)")
        expect(launcher.owned && launcher.serving, "owned: owned and serving")
        expect(r.urls.first?.absoluteString == "http://127.0.0.1:45678/", "owned: URL from its output")
        // The app's notes and the launcher's output, in launcher.log
        let logged = String(decoding: launcher.console.read(from: launcher.startOffset), as: UTF8.self)
        expect(launcher.console.path == paths.launcherLog &&
               logged.contains("# RAVE.app ") &&
               logged.contains(": starting \(rave) launcher --no-browser --exit-on-restart\n") &&
               logged.contains("\nURL: http://127.0.0.1:45678/\n"),
               "owned: the notes and the launcher's output are in launcher.log: \(logged)")
        expect(launcher.isLauncherOrigin(URL(string: "http://127.0.0.1:45678/apps?x=1")!), "same origin")
        expect(!launcher.isLauncherOrigin(URL(string: "http://127.0.0.1:45679/")!), "other port")
        expect(!launcher.isLauncherOrigin(URL(string: "https://127.0.0.1:45678/")!), "other scheme")
        expect(!launcher.isLauncherOrigin(URL(string: "http://localhost:45678/")!), "other host")
        let pid = launcher.process!.processIdentifier
        var stopped = false
        let began = Date()
        launcher.stop { stopped = true }
        expect(spin(until: { stopped }, timeout: 10), "owned: stopped")
        expect(Date().timeIntervalSince(began) < 2, "owned: SIGINT was enough")
        expect(!processExists(pid), "owned: process gone")
        expect(!FileManager.default.fileExists(atPath: paths.launcherRecord), "owned: launcher.dcf removed by the launcher")
        expect(r.events == ["ready"], "owned: no event at the stop \(r.events)")
    }
    do {
        setMode("restart")
        let r = Recorder()
        let launcher = makeController(r)
        launcher.start()
        expect(spin(until: { r.events.count >= 3 }, timeout: 20), "restart: events \(r.events)")
        expect(r.events == ["ready", "restarting", "ready"], "restart: ready, restarting, ready")
        expect(r.urls.map { $0.absoluteString } == ["http://127.0.0.1:45681/", "http://127.0.0.1:45682/"], "restart: the new URL")
        expect(launcher.serving, "restart: the new launcher is owned")
        var stopped = false
        launcher.stop { stopped = true }
        expect(spin(until: { stopped }, timeout: 10), "restart: stopped")
    }
    do {
        setMode("end3")
        let r = Recorder()
        let launcher = makeController(r)
        launcher.start()
        expect(spin(until: { r.events.count >= 2 }, timeout: 15), "end3: events \(r.events)")
        expect(r.events == ["ready", "ended 3"], "end3: ready, ended 3")
        expect(launcher.console.tail(since: launcher.startOffset).contains("something broke"), "end3: the tail has the error")
    }
    do {
        setMode("stubborn")
        let r = Recorder()
        let launcher = makeController(r)
        launcher.start()
        expect(spin(until: { r.events == ["ready"] }, timeout: 15), "stubborn: ready")
        let pid = launcher.process!.processIdentifier
        var stopped = false
        let began = Date()
        launcher.stop { stopped = true }
        expect(spin(until: { stopped }, timeout: 10), "stubborn: stopped")
        let took = Date().timeIntervalSince(began)
        expect(took >= 1.9 && took < 5, "stubborn: KILL after the stop timeout (\(took) s)")
        expect(!processExists(pid), "stubborn: process gone")
        expect(String(decoding: launcher.console.read(from: launcher.startOffset), as: UTF8.self).contains(": KILL"),
               "stubborn: KILL noted")
    }
    do {
        // A live launcher of another process, without the launcher marker (one
        // started from R): launcher.dcf names it
        setMode("attached")
        let other = spawn(["-c", "sleep 30; true"])
        writeLauncherRecord(pid: other.processIdentifier, port: 45692)
        let r = Recorder()
        let launcher = makeController(r)
        launcher.start()
        expect(spin(until: { r.events == ["ready"] }, timeout: 15), "attached: ready \(r.events)")
        expect(!launcher.owned && !launcher.serving, "attached: not owned")
        _ = spin(until: { !(launcher.process?.isRunning ?? false) }, timeout: 5)
        _ = spin(until: { false }, timeout: 0.5)
        expect(r.events == ["ready"], "attached: its start ending with 0 is no event \(r.events)")
        var stopped = false
        launcher.stop { stopped = true }
        expect(stopped, "attached: stop is done at once")
        expect(processExists(other.processIdentifier), "attached: the other launcher is not signalled")
        other.terminate()
        other.waitUntilExit()
    }
    do {
        // A second start while one is under way adds nothing; a stop drops it
        setMode("slow")
        let r = Recorder()
        let launcher = makeController(r)
        launcher.start()
        usleep(200_000)
        launcher.start()
        _ = spin(until: { false }, timeout: 1)
        let count = readHarness("count").trimmingCharacters(in: .whitespacesAndNewlines)
        expect(count == "1", "one process for two starts (count \(count))")
        expect(launcher.starting, "starting while under way")
        let pid = launcher.process!.processIdentifier
        var stopped = false
        launcher.stop { stopped = true }
        expect(spin(until: { stopped }, timeout: 10), "stop during the start")
        expect(!processExists(pid) && !launcher.starting, "the start is gone")
        _ = spin(until: { false }, timeout: 1.5)
        let after = readHarness("count").trimmingCharacters(in: .whitespacesAndNewlines)
        expect(after == "1" && r.events.isEmpty, "no relaunch, no event after the stop \(r.events)")
    }
    do {
        setMode("fail")
        let r = Recorder()
        let launcher = makeController(r)
        launcher.start()
        expect(spin(until: { !r.events.isEmpty }, timeout: 15), "fail: event")
        expect(r.events == ["failed: The RAVE launcher stopped before it was ready (exit status 1)."], "fail: \(r.events)")
        expect(launcher.console.tail(since: launcher.startOffset).contains("port 1 is in use"), "fail: the tail has R's message")
    }
    do {
        setMode("nourl")
        let r = Recorder()
        let launcher = makeController(r)
        launcher.start()
        expect(spin(until: { !r.events.isEmpty }, timeout: 15), "nourl: event")
        expect(r.events == ["failed: rave launcher ended without starting the launcher."], "nourl: \(r.events)")
    }
    do {
        // launcher.log is rotated while the launcher starts (copied and
        // emptied, as R does past 10 MB): the URL line comes after, short of
        // where the app had read to, and no launcher.dcf names the launcher
        setMode("truncated")
        appendBytes(Data(repeating: 0x2E, count: 4096) + Data("\n".utf8), to: paths.launcherLog)
        let r = Recorder()
        let launcher = makeController(r)
        launcher.startTimeout = 6
        launcher.start()
        expect(spin(until: { !r.events.isEmpty }, timeout: 15), "truncated: event")
        expect(r.events == ["ready"] && r.urls.first?.absoluteString == "http://127.0.0.1:45694/",
               "truncated: the URL printed after the rotation \(r.events)")
        expect(launcher.console.tail(since: launcher.startOffset).contains("URL: http://127.0.0.1:45694/"),
               "truncated: the tail is launcher.log as it is now")
        var stopped = false
        launcher.stop { stopped = true }
        expect(spin(until: { stopped }, timeout: 10), "truncated: stopped")
        // No launcher.dcf named it, so the app took it for a launcher that
        // runs already, which ends by itself, and did not signal it; this one
        // never ends by itself, so the driver ends it (SIGINT, its trap)
        if let child = launcher.process, child.isRunning {
            kill(child.processIdentifier, SIGINT)
            _ = spin(until: { !child.isRunning }, timeout: 5)
        }
        expect(!(launcher.process?.isRunning ?? false), "truncated: its launcher has ended")
    }
    do {
        // Another writer's "URL: " line (the commands the launcher runs write
        // into launcher.log too) comes before the launcher prints its own:
        // one for another host is not the launcher's address
        setMode("decoys")
        let r = Recorder()
        let launcher = makeController(r)
        launcher.start()
        appendBytes(Data("URL: http://rave-decoy.example:45695/\n".utf8), to: paths.launcherLog)
        expect(spin(until: { !r.events.isEmpty }, timeout: 15), "decoys: event")
        expect(r.events == ["ready"] && r.urls.first?.absoluteString == "http://127.0.0.1:45695/",
               "decoys: the launcher's own URL, not another host's \(r.events) \(r.urls)")
        expect(comesBefore(["URL: http://rave-decoy.example:45695/\n"], "URL: http://127.0.0.1:45695/\n",
                           in: launcher),
               "decoys: the other host's line is in launcher.log before the launcher's own")
        var stopped = false
        launcher.stop { stopped = true }
        expect(spin(until: { stopped }, timeout: 10), "decoys: stopped")
    }
    do {
        setMode("slow")
        let r = Recorder()
        let launcher = makeController(r)
        launcher.startTimeout = 2
        launcher.start()
        expect(spin(until: { !r.events.isEmpty }, timeout: 15), "slow: event")
        expect(r.events.first?.hasPrefix("failed: The RAVE launcher did not start") == true, "slow: \(r.events)")
        let pid = launcher.process!.processIdentifier
        expect(spin(until: { !processExists(pid) }, timeout: 10), "slow: the start was stopped")
    }
    do {
        let r = Recorder()
        let console = ConsoleLog(path: paths.launcherLog)
        let launcher = LauncherController(rave: harness + "/missing/bin/rave", paths: paths, console: console)
        launcher.onEvent = { event in
            if case .failed(let why) = event {
                r.events.append(why)
            }
        }
        launcher.start()
        expect(r.events.first?.hasPrefix("RAVE is not installed: ") == true, "missing rave: \(r.events)")
    }
}

// ---- nested run loops -------------------------------------------------------------

// RAVE.app's alerts (NSAlert.runModal()) and AppKit's .terminateLater run the
// main run loop again, in a mode of the common set, inside the main-thread
// block that got there: the failure alert comes from a launcher event, and
// its Quit starts the shut down. Whatever the app waits for in there must
// still come: delivered blocks, timers, command completions, and the
// launcher's events, polls and stop timer.
let nestedMode = RunLoop.Mode("RAVEDriverNestedMode")

// Runs `begin` in a block that onMain() delivers (with `viaGCD`, one that
// DispatchQueue.main delivers), then, inside that block, the main run loop
// in nestedMode until `done()` or `timeout`. Whether `done()` came true in
// there.
func insideNestedLoop(viaGCD: Bool = false, timeout: TimeInterval, begin: @escaping () -> Void,
                      done: @escaping () -> Bool) -> Bool {
    var inside: Bool?
    let body = {
        begin()
        let end = Date().addingTimeInterval(timeout)
        while !done() && Date() < end {
            _ = RunLoop.main.run(mode: nestedMode, before: Date().addingTimeInterval(0.05))
        }
        inside = done()
    }
    if viaGCD {
        DispatchQueue.main.async(execute: body)
    } else {
        onMain(body)
    }
    _ = spin(until: { inside != nil }, timeout: timeout + 30)
    return inside ?? false
}

func checkNestedLoops() {
    // nestedMode joins the common modes, as AppKit's modal panel mode does; a
    // port keeps it from being empty
    CFRunLoopAddCommonMode(CFRunLoopGetMain(), CFRunLoopMode(rawValue: nestedMode.rawValue as CFString))
    RunLoop.main.add(NSMachPort(), forMode: nestedMode)

    for viaGCD in [false, true] {
        let outer = viaGCD ? "a main-queue block" : "a delivered block"
        var blockRan = false
        var timerFired = false
        let inside = insideNestedLoop(viaGCD: viaGCD, timeout: 3, begin: {
            onMain { blockRan = true }
            mainTimer(after: 0.2) { timerFired = true }
        }, done: { blockRan && timerFired })
        expect(inside, "nested loop in \(outer): the next delivered block and a timer run")
        _ = spin(until: { blockRan && timerFired }, timeout: 5)
    }

    // Two deliveries in a row: the first runs a nested loop, and the second,
    // queued before the first ran, must still run inside it
    var second = false
    var insideFirst: Bool?
    onMain {
        let end = Date().addingTimeInterval(3)
        while !second && Date() < end {
            _ = RunLoop.main.run(mode: nestedMode, before: Date().addingTimeInterval(0.05))
        }
        insideFirst = second
    }
    onMain {
        second = true
    }
    _ = spin(until: { insideFirst != nil }, timeout: 10)
    expect(insideFirst == true, "nested loop: a block delivered right after the one that runs it runs in there")
    _ = spin(until: { second }, timeout: 5)

    var status: Int32?
    expect(insideNestedLoop(timeout: 5, begin: {
        runCommand("/bin/echo", ["nested"]) { done, _, _ in status = done }
    }, done: { status != nil }), "nested loop: a command's completion comes")
    _ = spin(until: { status != nil }, timeout: 5)

    do {
        setMode("fail")
        let r = Recorder()
        let launcher = makeController(r)
        expect(insideNestedLoop(timeout: 10, begin: { launcher.start() }, done: { !r.events.isEmpty }),
               "nested loop: a failed start's event comes")
        _ = spin(until: { !r.events.isEmpty }, timeout: 10)
    }
    do {
        setMode("owned")
        let r = Recorder()
        let launcher = makeController(r)
        expect(insideNestedLoop(timeout: 10, begin: { launcher.start() }, done: { r.events == ["ready"] }),
               "nested loop: the polls make a start ready")
        _ = spin(until: { r.events == ["ready"] }, timeout: 10)
        var stopped = false
        expect(insideNestedLoop(timeout: 10, begin: { launcher.stop { stopped = true } }, done: { stopped }),
               "nested loop: a stop sees the launcher end")
        _ = spin(until: { stopped }, timeout: 10)
    }
    do {
        setMode("stubborn")
        let r = Recorder()
        let launcher = makeController(r)
        launcher.start()
        _ = spin(until: { r.events == ["ready"] }, timeout: 15)
        var stopped = false
        expect(insideNestedLoop(timeout: 10, begin: { launcher.stop { stopped = true } }, done: { stopped }),
               "nested loop: the stop timer KILLs a launcher that ignores SIGINT")
        _ = spin(until: { stopped }, timeout: 10)
    }
    do {
        setMode("slow")
        let r = Recorder()
        let launcher = makeController(r)
        launcher.startTimeout = 1
        expect(insideNestedLoop(timeout: 10, begin: { launcher.start() }, done: { !r.events.isEmpty }),
               "nested loop: the start timeout fires")
        _ = spin(until: { !r.events.isEmpty }, timeout: 10)
        if let pid = launcher.process?.processIdentifier {
            _ = spin(until: { !processExists(pid) }, timeout: 10)
        }
    }
}

// ---- adopting a launcher that runs already ----------------------------------------

// A launcher of this account with this build's marker, which `rave launcher`
// reused (it printed the URL and ended with 0), is adopted: RAVE.app stops it
// as it stops its own (SIGINT, KILL after the stop timeout), checking the
// process's account and marker again before each signal, and starts `rave
// launcher` again once it has ended. A launcher without the marker (one
// started from an R console) stays attached: never signalled, never watched.
let launcherMarker = "rave-pkg-launcher:2099.01.1"

// A started launcher whose start reused `other` (launcher.dcf names it), once
// its page answers; an adopted `other` is looked for every `watchInterval`
func startReusing(_ other: Process, _ r: Recorder, watchInterval: TimeInterval = 0.3) -> LauncherController {
    setMode("attached")
    usleep(200_000)
    writeLauncherRecord(pid: other.processIdentifier, port: 45692)
    let launcher = makeController(r)
    launcher.watchInterval = watchInterval
    launcher.start()
    _ = spin(until: { r.events == ["ready"] }, timeout: 15)
    // The start that reused it has ended
    _ = spin(until: { !(launcher.process?.isRunning ?? false) }, timeout: 5)
    _ = spin(until: { false }, timeout: 0.3)
    return launcher
}

func checkAdoption() {
    expect(processUid(getpid()) == getuid(), "processUid of this process")
    expect(processUid(1) == 0, "processUid of launchd: root")
    expect(processUid(999_999) == nil, "processUid of no process")
    do {
        let other = spawn(["-c", "trap 'exit 0' INT; while :; do sleep 0.1; done", launcherMarker])
        let r = Recorder()
        let launcher = startReusing(other, r)
        expect(r.events == ["ready"], "adopt: ready, and the start that reused it ending with 0 is no event \(r.events)")
        expect(launcher.owned && launcher.serving, "adopt: a marked launcher of this account is adopted")
        expect(launcher.adopted && launcher.adoptedPid == other.processIdentifier, "adopt: the process launcher.dcf names")
        expect(launcher.console.tail(since: launcher.startOffset).contains("adopted the launcher that runs already"),
               "adopt: noted in launcher.log")
        var stopped = false
        let began = Date()
        launcher.stop { stopped = true }
        expect(spin(until: { stopped }, timeout: 10), "adopt: the stop ends")
        expect(Date().timeIntervalSince(began) < 3, "adopt: SIGINT was enough")
        _ = spin(until: { !other.isRunning }, timeout: 5)
        expect(!other.isRunning && other.terminationReason == .exit && other.terminationStatus == 0,
               "adopt: the adopted launcher got SIGINT (it ended with 0)")
        expect(r.events == ["ready"], "adopt: no event at the stop \(r.events)")
    }
    do {
        let other = spawn(["-c", "trap '' INT; while :; do sleep 0.1; done", launcherMarker])
        let r = Recorder()
        let launcher = startReusing(other, r)
        expect(launcher.owned, "adopt, stubborn: adopted")
        var stopped = false
        let began = Date()
        launcher.stop { stopped = true }
        expect(spin(until: { stopped }, timeout: 10), "adopt, stubborn: the stop ends")
        let took = Date().timeIntervalSince(began)
        expect(took >= 1.9 && took < 5, "adopt, stubborn: KILL after the stop timeout (\(took) s)")
        _ = spin(until: { !other.isRunning }, timeout: 5)
        expect(!other.isRunning && other.terminationReason == .uncaughtSignal && other.terminationStatus == SIGKILL,
               "adopt, stubborn: the adopted launcher got KILL")
    }
    do {
        // Its end starts `rave launcher` again, which makes the app's own
        let other = spawn(["-c", "trap 'exit 0' INT; while :; do sleep 0.1; done", launcherMarker])
        let r = Recorder()
        let launcher = startReusing(other, r)
        setMode("owned")
        kill(other.processIdentifier, SIGTERM)
        expect(spin(until: { r.events.count >= 3 }, timeout: 15), "adopt: events after its end \(r.events)")
        expect(r.events == ["ready", "restarting", "ready"], "adopt: its end starts rave launcher again \(r.events)")
        expect(launcher.serving && (launcher.process?.isRunning ?? false), "adopt: the new launcher is the app's own")
        var stopped = false
        launcher.stop { stopped = true }
        expect(spin(until: { stopped }, timeout: 10), "adopt: the new launcher stops")
        expect(readHarness("calls").contains("launcher interrupted"), "adopt: the new launcher got SIGINT")
    }
    // A program without the marker, as another program that got the process
    // id would be: it notes each SIGINT in $HARNESS_DIR/signals (bash runs
    // the trap after its 0.1 s sleep), and a KILL ends it
    let unmarked = harness + "/unmarked.sh"
    try? "trap 'echo INT >> \"$HARNESS_DIR/signals\"' INT\nwhile :; do sleep 0.1; done\n"
        .write(toFile: unmarked, atomically: true, encoding: .utf8)
    do {
        // The marker has gone from the process before the stop: no SIGINT
        try? FileManager.default.removeItem(atPath: harness + "/signals")
        let other = spawn(["-c", "sleep 3; exec /bin/bash \"$1/unmarked.sh\"", launcherMarker])
        let r = Recorder()
        let launcher = startReusing(other, r, watchInterval: 60)
        expect(launcher.adopted, "re-check: adopted while it has the marker")
        expect(spin(until: { !processHasMarker(other.processIdentifier, launcherMarker) }, timeout: 10),
               "re-check: the marker has gone")
        var stopped = false
        launcher.stop { stopped = true }
        expect(spin(until: { stopped }, timeout: 5), "re-check: the stop ends")
        _ = spin(until: { false }, timeout: 1)
        expect(other.isRunning && !readHarness("signals").contains("INT"),
               "re-check: a process without the marker gets no SIGINT (signals: \(readHarness("signals").trimmingCharacters(in: .whitespacesAndNewlines)))")
        other.terminate()
        other.waitUntilExit()
    }
    do {
        // The marker goes at the SIGINT (the program after it ignores
        // SIGINT): no KILL either
        try? FileManager.default.removeItem(atPath: harness + "/signals")
        let other = spawn(["-c", "trap 'exec /bin/bash \"$1/unmarked.sh\"' INT; while :; do sleep 0.1; done",
                           launcherMarker])
        let r = Recorder()
        let launcher = startReusing(other, r, watchInterval: 60)
        expect(launcher.adopted, "re-check: adopted")
        var stopped = false
        let began = Date()
        launcher.stop { stopped = true }
        expect(spin(until: { stopped }, timeout: 10), "re-check: the stop ends once the marker has gone")
        expect(Date().timeIntervalSince(began) < 1.9, "re-check: no wait for the KILL time")
        _ = spin(until: { false }, timeout: 2.5)
        expect(other.isRunning, "re-check: a process that lost the marker at SIGINT gets no KILL")
        other.terminate()
        other.waitUntilExit()
    }
    do {
        // Without the marker: attached, and its end is not watched
        let other = spawn(["-c", "sleep 30; true"])
        let r = Recorder()
        let launcher = startReusing(other, r)
        expect(!launcher.owned && !launcher.serving, "attached: a launcher without the marker is not adopted")
        other.terminate()
        other.waitUntilExit()
        _ = spin(until: { false }, timeout: 2.5)
        expect(r.events == ["ready"], "attached: its end starts nothing \(r.events)")
    }
    do {
        // Another build's marker: attached, never signalled
        let other = spawn(["-c", "sleep 30; true", "rave-pkg-launcher:2099.01.11"])
        let r = Recorder()
        let launcher = startReusing(other, r)
        expect(!launcher.owned, "attached: a launcher of another build is not adopted")
        var stopped = false
        launcher.stop { stopped = true }
        expect(stopped && other.isRunning, "attached: a launcher of another build is not signalled")
        other.terminate()
        other.waitUntilExit()
    }
}

// ---- shutting down ------------------------------------------------------------------

// LauncherController.shutDown(): waits while an install or update of the
// build runs, then runs `rave session stop --all` (when asked), then stops
// the launcher; `status` gets each step as it begins
func calls() -> [String] {
    return readHarness("calls").split(separator: "\n").map(String.init)
}

// Stand-in RAVE sessions for the app's own stop of the sessions. session.sh:
// $1 the harness folder, $2 a name, $3 what it does at TERM (end: notes it
// and ends; ignore: notes it and stays, so only a KILL ends it; drop: notes
// it and runs a program without the marker, in the same process; tree: as
// end, after it has started the processes of a session that runs jobs, see
// below), then the session marker. Each TERM is a line "TERM <name>" in
// $HARNESS_DIR/session-signals; the file session-<name>.ready says the trap
// is set. bystander.sh leads a process group with session `member` in it
// (its pid in $HARNESS_DIR/member.pid), and stays.
// A `tree` session leaves an orphan in its own process group
// (tree-orphan.pid), and starts a job with job control (set -m), so the job
// leads a process group of its own, as a callr job does (tree-job.pid); the
// job leaves an orphan in its group (tree-job-orphan.pid). loop.sh writes its
// pid to $1/$2.pid and stays; it ends at TERM.
func writeSessionScripts() {
    try? """
    case "$3" in
      end) trap 'echo "TERM $2" >> "$1/session-signals"; exit 0' TERM ;;
      ignore) trap 'echo "TERM $2" >> "$1/session-signals"' TERM ;;
      drop) trap 'echo "TERM $2" >> "$1/session-signals"; exec /bin/bash -c "while :; do sleep 0.1; done" unmarked "$1"' TERM ;;
      tree)
        trap 'echo "TERM $2" >> "$1/session-signals"; exit 0' TERM
        ( /bin/bash "$1/loop.sh" "$1" tree-orphan & )
        set -m
        /bin/bash "$1/tree-job.sh" "$1" &
        set +m
        ;;
    esac
    touch "$1/session-$2.ready"
    while :; do sleep 0.1; done

    """.write(toFile: harness + "/session.sh", atomically: true, encoding: .utf8)
    try? """
    /bin/bash "$1/session.sh" "$1" member end rave-pkg-start:2099.01.1 &
    echo $! > "$1/member.pid"
    while :; do sleep 0.1; done

    """.write(toFile: harness + "/bystander.sh", atomically: true, encoding: .utf8)
    try? """
    ( /bin/bash "$1/loop.sh" "$1" tree-job-orphan & )
    echo $$ > "$1/tree-job.pid"
    while :; do sleep 0.1; done

    """.write(toFile: harness + "/tree-job.sh", atomically: true, encoding: .utf8)
    try? """
    echo $$ > "$1/$2.pid"
    while :; do sleep 0.1; done

    """.write(toFile: harness + "/loop.sh", atomically: true, encoding: .utf8)
    // unrecorded.sh ($1 the harness folder, $2 a name, $3 R's code): a session
    // that no record names. It forks a worker, a subshell that keeps its
    // command line (its pid in $1/$2-fork.pid), and stays; both end at TERM.
    try? """
    ( while :; do sleep 0.1; done ) &
    echo $! > "$1/$2-fork.pid"
    while :; do sleep 0.1; done

    """.write(toFile: harness + "/unrecorded.sh", atomically: true, encoding: .utf8)
}

// A session that no record names, as `rave start` in Terminal starts one
// under `root`: unrecorded.sh, leading a process group of its own, with R's
// code on its command line as R's front end shows it (the library line of
// `root`, a space as ~+~, then the session marker). Its forked worker comes
// back as well.
func spawnUnrecorded(_ name: String, root: String) -> (session: Process, worker: pid_t) {
    let code = ".libPaths(c(\"" + root.replacingOccurrences(of: " ", with: "~+~") +
        "/r9.9/library\",~+~.libPaths()))~n~#~+~rave-pkg-start:2099.01.1"
    try? FileManager.default.removeItem(atPath: harness + "/\(name)-fork.pid")
    let p = spawn(["-c", "exec >/dev/null 2>&1; exec /usr/bin/perl -e 'setpgrp(0,0); exec @ARGV' /bin/bash "
                   + "\"$2/unrecorded.sh\" \"$2\" \(name) \"$1\"", "x", code])
    var worker: pid_t = 0
    _ = spin(until: {
        worker = harnessPid("\(name)-fork.pid")
        return worker > 0 && (processArguments(worker)?.contains(code) ?? false)
    }, timeout: 5)
    return (p, worker)
}

// The pid in the harness file `name`, or 0
func harnessPid(_ name: String) -> pid_t {
    return pid_t(readHarness(name).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
}

// The parent of a process (sysctl KERN_PROC_PID), or -1 when there is none
func parentPid(_ pid: pid_t) -> pid_t {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard pid > 0, sysctl(&name, 4, &info, &size, nil, 0) == 0, size >= MemoryLayout<kinfo_proc>.stride else {
        return -1
    }
    return info.kp_eproc.e_ppid
}

// KILL to a process a stand-in left, when its command line still has the
// harness path (so a pid another program has taken over is left alone)
func killStandIn(_ pid: pid_t) {
    if pid > 1, processArguments(pid)?.contains(where: { $0.contains(harness) }) ?? false {
        kill(pid, SIGKILL)
    }
}

// A stand-in session (session.sh) that leads a process group of its own, with
// its record Session-<name>/server.dcf. Its output goes to /dev/null, so one
// that a failed check leaves running does not hold the driver's output open.
func spawnSession(_ name: String, _ atTerm: String, marker: String = "rave-pkg-start:2099.01.1") -> Process {
    let p = spawn(["-c", "exec >/dev/null 2>&1; exec /usr/bin/perl -e 'setpgrp(0,0); exec @ARGV' /bin/bash "
                   + "\"$1/session.sh\" \"$1\" \(name) \(atTerm) \(marker)", "x"])
    let ready = harness + "/session-\(name).ready"
    _ = spin(until: { FileManager.default.fileExists(atPath: ready) && processHasMarker(p.processIdentifier, marker) },
             timeout: 5)
    session("Session-261215-050000-me-" + name, p.processIdentifier, "")
    return p
}

// Ends a stand-in that leads its own process group (spawnSession(), the
// bystander), whatever it does at TERM, and waits for it
func killGroup(_ p: Process) {
    kill(-p.processIdentifier, SIGKILL)
    kill(p.processIdentifier, SIGKILL)
    p.waitUntilExit()
}

func sessionSignals() -> [String] {
    return readHarness("session-signals").split(separator: "\n").map(String.init).sorted()
}

// The launcher.log lines of the app's own stop of a session since `offset`
func consoleStops(since offset: UInt64) -> [String] {
    let text = String(decoding: ConsoleLog(path: paths.launcherLog).read(from: offset), as: UTF8.self)
    return text.split(separator: "\n").map(String.init).filter { $0.contains(": stopping session ") }
}

func removeSessionRecords() {
    for folder in (try? FileManager.default.contentsOfDirectory(atPath: paths.logs)) ?? []
    where folder.hasPrefix("Session-") {
        try? FileManager.default.removeItem(atPath: paths.logs + "/" + folder)
    }
}

func checkShutdown() {
    writeSessionScripts()
    do {
        setMode("owned")
        let r = Recorder()
        let launcher = makeController(r)
        launcher.changePollInterval = 0.3
        launcher.start()
        expect(spin(until: { r.events == ["ready"] }, timeout: 15), "shut down: ready \(r.events)")
        let pid = launcher.process?.processIdentifier ?? 0
        // launcher.log is past its limit, and the change writes into it (as
        // every command the launcher runs does) before and after the shut down
        // begins
        let fm = FileManager.default
        try? fm.removeItem(atPath: paths.launcherLog + ".1")
        appendBytes(Data(repeating: 0x41, count: 10 * 1024 * 1024) + Data("\n".utf8), to: paths.launcherLog)
        let change = spawn(["-c", "echo 'change line 1' >> \"$1\"; sleep 2; echo 'change line 2' >> \"$1\"",
                            "x\n# rave-pkg-change:2099.01.1\ny", paths.launcherLog])
        usleep(300_000)
        var steps: [String] = []
        var finished = false
        let began = Date()
        expect(launcher.shutdownStep == nil, "shut down: no step before it begins")
        launcher.shutDown(stopSessions: true, status: { steps.append("\($0)") }, done: { finished = true })
        // What RAVE.app's window, made 1.5 s later, shows
        expect(spin(until: { launcher.shutdownStep == .waitingForChanges }, timeout: 5) && change.isRunning,
               "shut down: the step under way is waiting for the change while it runs")
        expect(!fm.fileExists(atPath: paths.launcherLog + ".1") && launcher.console.size() > launcher.console.limit,
               "shut down: launcher.log, past its limit, is not rotated while the change runs")
        expect(spin(until: { finished }, timeout: 20), "shut down: done")
        expect(launcher.shutdownStep == .stoppingLauncher, "shut down: the last step is kept")
        expect(steps == ["waitingForChanges", "stoppingSessions", "stoppingLauncher"], "shut down: the steps \(steps)")
        expect(Date().timeIntervalSince(began) >= 1.2, "shut down: it waited for the change")
        expect(calls() == ["session stop --all", "launcher interrupted"],
               "shut down: the sessions once the change had ended, then the launcher (calls \(calls()))")
        expect(!change.isRunning && !processExists(pid) && !launcher.serving, "shut down: nothing runs")
        // Rotated once the change had ended, just before `session stop --all`:
        // launcher.log.1 has the change's output whole, and the wait; launcher.log
        // starts again with the sessions' stop
        let older = String(decoding: fm.contents(atPath: paths.launcherLog + ".1") ?? Data(), as: UTF8.self)
        let now = String(decoding: launcher.console.read(from: 0), as: UTF8.self)
        expect(older.contains("change line 1\n") && older.contains("change line 2\n") &&
               older.contains(": an install or update of RAVE runs: waiting for it to finish\n"),
               "shut down: launcher.log.1 has the change's output, whole, and the wait for it")
        expect(!now.contains("change line") && now.contains(": running \(rave) session stop --all\n"),
               "shut down: launcher.log starts again with the sessions' stop: \(now.prefix(400))")
    }
    do {
        setMode("owned")
        let r = Recorder()
        let launcher = makeController(r)
        launcher.start()
        expect(spin(until: { r.events == ["ready"] }, timeout: 15), "shut down, sessions kept: ready \(r.events)")
        var steps: [String] = []
        var finished = false
        launcher.shutDown(stopSessions: false, status: { steps.append("\($0)") }, done: { finished = true })
        expect(spin(until: { finished }, timeout: 10), "shut down, sessions kept: done")
        expect(steps == ["stoppingLauncher"], "shut down, sessions kept: the launcher only \(steps)")
        expect(calls() == ["launcher interrupted"], "shut down, sessions kept: no session stop (calls \(calls()))")
    }
    do {
        // Quit in a failure alert: the shut down runs inside its nested loop
        setMode("owned")
        let r = Recorder()
        let launcher = makeController(r)
        launcher.start()
        expect(spin(until: { r.events == ["ready"] }, timeout: 15), "shut down, nested: ready \(r.events)")
        var finished = false
        expect(insideNestedLoop(timeout: 15, begin: {
            launcher.shutDown(stopSessions: true, status: { _ in }, done: { finished = true })
        }, done: { finished }), "shut down, nested: it ends inside a nested run loop")
        _ = spin(until: { finished }, timeout: 15)
        expect(calls() == ["session stop --all", "launcher interrupted"], "shut down, nested: in order (calls \(calls()))")
    }
    do {
        // `rave session stop --all` fails: the app stops the sessions itself,
        // of every build. Each session goes with its descendants and the
        // process groups they lead (TREE's job and the orphans); the group
        // of another program (the bystander's, with session `member` in it)
        // is never signalled.
        setMode("owned")
        try? "fails".write(toFile: harness + "/stop-mode", atomically: true, encoding: .utf8)
        let r = Recorder()
        let launcher = makeController(r)
        launcher.start()
        expect(spin(until: { r.events == ["ready"] }, timeout: 15), "own stop: ready \(r.events)")
        let leader = spawnSession("LEAD", "end")
        let bystander = spawn(["-c", "exec >/dev/null 2>&1; exec /usr/bin/perl -e 'setpgrp(0,0); exec @ARGV' "
                               + "/bin/bash \"$1/bystander.sh\" \"$1\"", "x"])
        var member: pid_t = 0
        _ = spin(until: {
            member = harnessPid("member.pid")
            return FileManager.default.fileExists(atPath: harness + "/session-member.ready") &&
                processHasMarker(member, "rave-pkg-start:2099.01.1")
        }, timeout: 5)
        expect(member > 0 && getpgid(member) == bystander.processIdentifier && getpgid(leader.processIdentifier) ==
               leader.processIdentifier, "own stop: one session leads its group, one is in the bystander's")
        session("Session-261215-050000-me-MEMB", member, "")
        let otherBuild = spawnSession("OTHR", "end", marker: "rave-pkg-start:2099.01.11")
        let tree = spawnSession("TREE", "tree")
        var orphan: pid_t = 0
        var job: pid_t = 0
        var jobOrphan: pid_t = 0
        _ = spin(until: {
            orphan = harnessPid("tree-orphan.pid")
            job = harnessPid("tree-job.pid")
            jobOrphan = harnessPid("tree-job-orphan.pid")
            return orphan > 0 && job > 0 && jobOrphan > 0 && parentPid(orphan) == 1 && parentPid(jobOrphan) == 1
        }, timeout: 5)
        let treePid = tree.processIdentifier
        expect(getpgid(orphan) == treePid && parentPid(orphan) == 1 && parentPid(job) == treePid && getpgid(job) == job &&
               getpgid(jobOrphan) == job && parentPid(jobOrphan) == 1,
               "own stop: TREE has an orphan in its group, and a job that leads a group with an orphan in it")
        let offset = ConsoleLog(path: paths.launcherLog).size()
        var steps: [String] = []
        var finished = false
        launcher.shutDown(stopSessions: true, status: { steps.append("\($0)") }, done: { finished = true })
        expect(spin(until: { finished }, timeout: 20), "own stop: done")
        expect(steps == ["stoppingSessions", "stoppingLauncher"], "own stop: the steps \(steps)")
        expect(calls() == ["session stop --all", "launcher interrupted"], "own stop: after the command failed (calls \(calls()))")
        expect(sessionSignals() == ["TERM LEAD", "TERM OTHR", "TERM TREE", "TERM member"],
               "own stop: each session of either build got TERM \(sessionSignals())")
        expect(spin(until: {
            !leader.isRunning && !processExists(member) && !otherBuild.isRunning && !tree.isRunning
        }, timeout: 5), "own stop: the sessions of both builds have ended")
        expect(spin(until: { !processExists(orphan) && !processExists(job) && !processExists(jobOrphan) }, timeout: 5),
               "own stop: TREE's job and both orphans have ended")
        expect(bystander.isRunning, "own stop: the leader of the group a session is in gets nothing")
        let stops = consoleStops(since: offset)
        // One line for each session, with the processes and groups it took
        func took(_ name: String, _ groups: String) -> Bool {
            return stops.contains {
                $0.range(of: "-\(name) \\(process [0-9]+\\): TERM to [0-9]+ process(es)? and \(groups)$",
                         options: .regularExpression) != nil
            }
        }
        expect(stops.count == 4 && took("LEAD", "1 process group") && took("MEMB", "0 process groups") &&
               took("OTHR", "1 process group") && took("TREE", "2 process groups"),
               "own stop: one launcher.log line for each session \(stops)")
        for process in [leader, bystander, otherBuild, tree] {
            killGroup(process)
        }
        for pid in [orphan, job, jobOrphan] {
            killStandIn(pid)
        }
        removeSessionRecords()
    }
    do {
        // `rave session stop --all` runs past its time: the app's own stop. A
        // session that ignores TERM gets KILL after sessionKillTimeout, and so
        // does one that runs another program after TERM: it is the same
        // process (same pid and start time), without the marker now.
        setMode("owned")
        try? "hangs".write(toFile: harness + "/stop-mode", atomically: true, encoding: .utf8)
        let r = Recorder()
        let launcher = makeController(r)
        launcher.sessionStopTimeout = 1
        launcher.sessionKillTimeout = 1
        launcher.start()
        expect(spin(until: { r.events == ["ready"] }, timeout: 15), "own stop after the time: ready \(r.events)")
        let stubborn = spawnSession("STUB", "ignore")
        let dropped = spawnSession("DROP", "drop")
        let offset = ConsoleLog(path: paths.launcherLog).size()
        var finished = false
        let began = Date()
        launcher.shutDown(stopSessions: true, status: { _ in }, done: { finished = true })
        expect(spin(until: { finished }, timeout: 20), "own stop after the time: done")
        expect(Date().timeIntervalSince(began) >= 1.9, "own stop after the time: the command's time, then the KILL time")
        expect(sessionSignals() == ["TERM DROP", "TERM STUB"], "own stop after the time: TERM to both \(sessionSignals())")
        expect(spin(until: { !stubborn.isRunning }, timeout: 5), "own stop after the time: a session that ignores TERM gets KILL")
        expect(spin(until: { !dropped.isRunning }, timeout: 5),
               "own stop after the time: a session that ran another program at TERM gets KILL")
        let text = String(decoding: ConsoleLog(path: paths.launcherLog).read(from: offset), as: UTF8.self)
        let kills = text.split(separator: "\n").filter { $0.range(of: "did not stop within 1 s: KILL to [0-9]+ process",
                                                                  options: .regularExpression) != nil }
        expect(kills.count == 2, "own stop after the time: a launcher.log line for each KILL \(kills)")
        for process in [stubborn, dropped] {
            killGroup(process)
        }
        removeSessionRecords()
    }
    do {
        // Sessions that no record names (`rave start` in Terminal): the close
        // decision counts the one under this installation's root, not its
        // forked worker nor another root's session; the app's own stop takes
        // it with its worker, and leaves the other root's alone.
        setMode("owned")
        try? "fails".write(toFile: harness + "/stop-mode", atomically: true, encoding: .utf8)
        let r = Recorder()
        let launcher = makeController(r)
        launcher.start()
        expect(spin(until: { r.events == ["ready"] }, timeout: 15), "unrecorded: ready \(r.events)")
        expect(launcher.runningSessionCount() == 0, "unrecorded: no session runs yet (\(launcher.runningSessionCount()))")
        let (mine, worker) = spawnUnrecorded("UNRE", root: resolvedHarness + "/root")
        let (other, otherWorker) = spawnUnrecorded("ELSE", root: resolvedHarness + "/other root")
        expect(worker > 0 && parentPid(worker) == mine.processIdentifier && otherWorker > 0,
               "unrecorded: each session forked a worker with its command line")
        let count = launcher.runningSessionCount()
        expect(count == 1, "unrecorded: the close decision counts the session, not its worker nor another root's (\(count))")
        let offset = ConsoleLog(path: paths.launcherLog).size()
        var finished = false
        launcher.shutDown(stopSessions: true, status: { _ in }, done: { finished = true })
        expect(spin(until: { finished }, timeout: 20), "unrecorded: done")
        expect(calls() == ["session stop --all", "launcher interrupted"],
               "unrecorded: the app's own stop, after the command failed (calls \(calls()))")
        expect(spin(until: { !mine.isRunning && !processExists(worker) }, timeout: 5),
               "unrecorded: the session and its worker have ended")
        expect(other.isRunning && processExists(otherWorker), "unrecorded: another root's session runs on")
        let stops = consoleStops(since: offset)
        let named = "stopping session without a record \\(process \(mine.processIdentifier)\\): " +
            "TERM to [0-9]+ processes and 1 process group$"
        expect(stops.count == 1 && stops[0].range(of: named, options: .regularExpression) != nil,
               "unrecorded: one launcher.log line, the session named by its pid \(stops)")
        for process in [mine, other] {
            killGroup(process)
        }
        for pid in [worker, otherWorker] {
            killStandIn(pid)
        }
    }
    do {
        // `rave` is missing: the app stops the sessions itself, of every
        // build, as always.
        setMode("owned")
        let console = ConsoleLog(path: paths.launcherLog)
        let launcher = LauncherController(rave: harness + "/missing/bin/rave", paths: paths, console: console)
        let alone = spawnSession("MISS", "end")
        var steps: [String] = []
        var finished = false
        launcher.shutDown(stopSessions: true, status: { steps.append("\($0)") }, done: { finished = true })
        expect(spin(until: { finished }, timeout: 10), "rave missing: done")
        expect(steps == ["stoppingSessions", "stoppingLauncher"], "rave missing: the steps \(steps)")
        expect(sessionSignals() == ["TERM MISS"], "rave missing: the session got TERM \(sessionSignals())")
        expect(spin(until: { !alone.isRunning }, timeout: 5), "rave missing: the session has ended")
        killGroup(alone)
        removeSessionRecords()
    }
    do {
        // Nothing to wait for, stop or run (no build): done before it returns,
        // so RAVE.app answers .terminateNow
        let console = ConsoleLog(path: paths.launcherLog)
        let launcher = LauncherController(rave: harness + "/missing/bin/rave", paths: paths, console: console)
        var finished = false
        launcher.shutDown(stopSessions: true, status: { _ in }, done: { finished = true })
        expect(finished, "shut down with nothing to do: done before it returns")
    }
}

@main
enum LauncherDriver {
    static func main() {
        guard !harness.isEmpty, FileManager.default.isExecutableFile(atPath: rave) else {
            print("HARNESS_DIR must name a folder with root/current/bin/rave")
            exit(2)
        }
        setbuf(stdout, nil)
        checkHelpers()
        checkConsole()
        checkLauncherAddress()
        checkSessionsAndChanges()
        checkLauncher()
        checkNestedLoops()
        checkAdoption()
        checkShutdown()
        for process in spawned where process.isRunning {
            process.terminate()
        }
        print("\(checks) checks, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
