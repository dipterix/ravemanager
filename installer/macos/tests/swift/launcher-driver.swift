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
    for name in ["count", "ready", "calls"] {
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
    let console = ConsoleLog(path: paths.console)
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
}

// ---- console rotation -----------------------------------------------------------

func checkConsole() {
    try? FileManager.default.createDirectory(atPath: paths.launcherLogs, withIntermediateDirectories: true)
    let big = Data(repeating: 0x41, count: 10 * 1024 * 1024)
    FileManager.default.createFile(atPath: paths.console, contents: big)
    let rotating = ConsoleLog(path: paths.console)
    expect(rotating.prepare(), "console.log opens")
    expect(rotating.size() == 0 && FileManager.default.fileExists(atPath: paths.console + ".1"),
           "a 10 MB console.log becomes console.log.1")
    rotating.note("hello")
    expect(String(decoding: rotating.read(from: 0), as: UTF8.self).hasPrefix("# RAVE.app "), "a note line")
    let small = ConsoleLog(path: paths.console)
    small.prepare()
    expect(small.size() > 0, "a small console.log is kept")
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
    expect(found.map { $0.id } == ["session-261215-010000-me-AAAA"], "running sessions: \(found.map { $0.id })")
    expect(found.first?.url?.absoluteString == "http://127.0.0.1:47001/", "session URL")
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
    expect(runningSessions(paths: paths, marker: "rave-pkg-start:2099.01.1").isEmpty, "no session once it ended")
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
        let console = ConsoleLog(path: paths.console)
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
               "adopt: noted in console.log")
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

func checkShutdown() {
    do {
        setMode("owned")
        let r = Recorder()
        let launcher = makeController(r)
        launcher.changePollInterval = 0.3
        launcher.start()
        expect(spin(until: { r.events == ["ready"] }, timeout: 15), "shut down: ready \(r.events)")
        let pid = launcher.process?.processIdentifier ?? 0
        let change = spawn(["-c", "sleep 2; true", "x\n# rave-pkg-change:2099.01.1\ny"])
        usleep(300_000)
        var steps: [String] = []
        var finished = false
        let began = Date()
        launcher.shutDown(stopSessions: true, status: { steps.append("\($0)") }, done: { finished = true })
        expect(spin(until: { finished }, timeout: 20), "shut down: done")
        expect(steps == ["waitingForChanges", "stoppingSessions", "stoppingLauncher"], "shut down: the steps \(steps)")
        expect(Date().timeIntervalSince(began) >= 1.2, "shut down: it waited for the change")
        expect(calls() == ["session stop --all", "launcher interrupted"],
               "shut down: the sessions once the change had ended, then the launcher (calls \(calls()))")
        expect(!change.isRunning && !processExists(pid) && !launcher.serving, "shut down: nothing runs")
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
        // Nothing to wait for, stop or run (no build): done before it returns,
        // so RAVE.app answers .terminateNow
        let console = ConsoleLog(path: paths.console)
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
