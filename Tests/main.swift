import Foundation

setlinebuf(stdout) // Keep the results printed before a failed check.

// Exercise the real feedback wire format and owner renderer in a separate
// process. Substitute a recording backend only at the WindowServer boundary.
if CommandLine.arguments.contains("--mock-owner") {
    let recorder = Fake()
    let target = OwnerRenderer(recorder, window: 10)
    while let line = readLine() {
        let feedback = try JSONDecoder().decode(Feedback.self, from: Data(line.utf8))
        if case .warp(let frame) = feedback {
            if let reply = target.present(frame, at: Point(300, -50)) {
                send(reply, to: .standardOutput)
            }
        }
    }
    precondition(!recorder.warped && recorder.cleared == 2)
    exit(0)
}

let origin = Point(-610, 98)
let test = Jelly(origin: origin)
precondition(MemoryLayout<Vertex>.stride == 16)
precondition(test.vertices.count == 25)
precondition(test.vertices.first == Vertex(0, 0, -610, 98))
precondition(test.vertices.last == Vertex(440, 300, -170, 398))
precondition(test.testVertices[12] == Vertex(220, 150, -326, 248))
precondition(test.testVertices[14] == Vertex(440, 150, -106, 248))
print("PASS: row-major 5x5, 400-byte mesh and negative display coordinates")

func checkOrientation(_ vertices: [Vertex]) {
    func area(_ i: Int, _ j: Int, _ k: Int) -> Float {
        let a = vertices[j] - vertices[i], b = vertices[k] - vertices[i]
        return a.z * b.w - b.z * a.w
    }
    for i in 0..<20 where i % 5 < 4 {
        precondition(area(i, i + 1, i + 5) > 0 && area(i + 6, i + 5, i + 1) > 0)
        precondition(area(i, i + 1, i + 6) > 0 && area(i, i + 6, i + 5) > 0)
    }
}

for grab in [Point.zero, Jelly.size, Point(220, 150), Point(18, 299.5), Point(181.5, 32)] {
    var model = Jelly(origin: origin, grab: grab)
    let pin = model.pin!
    precondition(model.rest[pin] == grab)
    var end = origin
    for i in 1...120 {
        end = origin + Point(sin(Double(i) / 12) * 500, Double(i) * 4)
        model.step(to: end)
        let mesh = model.vertices
        checkOrientation(mesh)
        precondition(mesh[pin].z == Float(end.x + grab.x) && mesh[pin].w == Float(end.y + grab.y))
    }
    model.release()
    precondition(!model.settled)
    for _ in 0..<180 {
        model.step(to: end)
        checkOrientation(model.vertices)
    }
    precondition(model.settled && model.pin == nil)
}
print("PASS: corner, center, fractional and off-grid pins, positive triangle areas and release")

var pull = Jelly(origin: .zero, grab: Point(180, 34))
let end = Point(80, 0)
pull.step(to: end)
let lag = end.x + Jelly.size.x - Double(pull.vertices[24].z)
precondition(lag > 10)
pull.release()
var overshoot = 0.0
var count = 0
while !pull.settled && count < 240 {
    pull.step(to: end)
    overshoot = max(overshoot, Double(pull.vertices[24].z) - end.x - Jelly.size.x)
    count += 1
}
precondition(overshoot > 1 && count < 150)
print(String(format: "PASS: 80pt pull, %.1fpt lag, %.1fpt overshoot, %.3fs to settle",
             lag, overshoot, Double(count) * Jelly.dt))

// Stand-in tests only. A zero return with unchanged hit geometry must not
// produce a successful cross-process result.
final class Fake: WindowBackend {
    let method = "mock"
    func rights(_ id: UInt32) -> String { "mock" }
    var applied = 0, cleared = 0, placed: [Point] = []
    var lastPayload: [Vertex] = []
    var warped = false, ignoresWarp = false
    var error: Int32 = 0
    var listed = true, canPlace = false
    func owner(_ id: UInt32) -> Int32? { listed ? (id == 10 ? 42 : 99) : nil }
    func hit(_ id: UInt32, at point: Point) -> Bool {
        let x = point.x - origin.x - (warped ? Jelly.testShift : 0)
        return x >= 0 && x <= Jelly.size.x
    }
    func apply(_ mesh: [Vertex], to id: UInt32) -> Int32 {
        precondition(id == 10 && (mesh.count == 25 || mesh.count == WarpGrid.side * WarpGrid.side))
        lastPayload = mesh
        applied += 1
        warped = !ignoresWarp
        return error
    }
    func place(_ mesh: [Vertex], on id: UInt32, at origin: Point) -> Int32 {
        placed.append(origin)
        return apply(mesh, to: id)
    }
    func clear(_ id: UInt32) -> Int32 {
        precondition(id == 10)
        cleared += 1
        warped = false
        return 0
    }
}
let backend = Fake()
let driver = Driver("mock", backend, automated: true, pid: 42) { _ in }
driver.handle(.ready(window: 7, pid: 42))
driver.handle(.probe(origin))
precondition(backend.applied == 0)
driver.handle(.ready(window: 10, pid: 42))
driver.handle(.press(origin - Point(48, 0), Point(182, 38)))
driver.handle(.move(origin))
driver.handle(.release)
let start = ProcessInfo.processInfo.systemUptime
for i in 1...180 { driver.tick(now: start + Double(i) * Jelly.dt) }
precondition(backend.applied > 0 && backend.cleared == 1)
RunLoop.main.run(until: Date().addingTimeInterval(0.25))
for ignore in [false, true] {
    backend.ignoresWarp = ignore
    driver.handle(.probe(origin))
    RunLoop.main.run(until: Date().addingTimeInterval(2.4))
    precondition(driver.passed == !ignore && !backend.warped)
}
driver.handle(.probe(origin))
driver.handle(.cancel)
backend.error = 1000
driver.handle(.probe(origin))
precondition(backend.cleared == 5 && !backend.warped)
print("PASS: mocked owner check, clear on release, no-op detection, cancel and error recovery")

let rights = WindowRights(query: { connection, window, first, additional, sharing in
    guard connection == 12 && window == 10 else { return 45 }
    first.pointee = 4
    additional.pointee = 0
    sharing.pointee = 0x30000
    return 0
})
let sample = rights.describe(connection: 12, window: 10)
precondition(sample.contains("presenter(first)=true") && sample.contains("presenter(additional)=false"))
precondition(rights.describe(connection: 12, window: 99) == "query error=45")
precondition(EdgeResponse([false, false, false]) == .inconclusive)

// Model two different connections looking at the same window. The
// controller's request is ignored. The owner can move the hit area.
let surface = Fake()
surface.ignoresWarp = true
var replayOrigin: Point?
let experiment = Driver("comparison", surface, automated: true, pid: 42,
                        inspectRights: true, ownerControl: true) {
    if case .replay(let requested) = $0 { replayOrigin = requested }
}
experiment.handle(.ready(window: 10, pid: 42))
experiment.handle(.press(origin - Point(48, 0), Point(182, 38)))
experiment.handle(.move(origin))
experiment.handle(.release)
let t0 = ProcessInfo.processInfo.systemUptime
for i in 1...180 { experiment.tick(now: t0 + Double(i) * Jelly.dt) }
RunLoop.main.run(until: Date().addingTimeInterval(0.25))
experiment.handle(.probe(origin))
RunLoop.main.run(until: Date().addingTimeInterval(3.1))
precondition(replayOrigin == origin && !surface.warped && !experiment.passed)
let control = OwnerCalibration(surface)
let controllerPayload = surface.lastPayload
surface.ignoresWarp = false
let moved = control.apply(window: 10, actual: origin + Point(5, 0), expected: origin)
guard case .ownerResult(_, true, -1, _) = moved else { fatalError("Moved window accepted") }
precondition(!surface.warped && control.clear() == nil)
let response = control.apply(window: 10, actual: origin, expected: replayOrigin!)
precondition(surface.warped && controllerPayload == surface.lastPayload)
experiment.handle(try JSONDecoder().decode(Input.self, from: JSONEncoder().encode(response)))
RunLoop.main.run(until: Date().addingTimeInterval(0.4))
experiment.handle(control.clear()!)
RunLoop.main.run(until: Date().addingTimeInterval(0.25))
precondition(!surface.warped && control.clear() == nil && experiment.comparisonComplete)
precondition(experiment.comparison.contains("controller=unchanged owner=shifted restored=true"))
print("PASS: read-only mask reporting, matched owner replay, independent results and restoration")

let early = Fake()
early.listed = false
var status = ""
let startup = Driver("startup", early, automated: false, pid: 42) {
    if case .status(let message) = $0 { status = message }
}
startup.handle(.ready(window: 10, pid: 43))
startup.handle(.probe(origin))
precondition(early.applied == 0)
startup.handle(.ready(window: 10, pid: 42))
startup.handle(.probe(origin))
precondition(early.applied == 1 && status.hasPrefix("Probe sent"))
startup.handle(.click(Point(204, 30), Point(204, 30)))
precondition(early.cleared == 0 && status.hasPrefix("Probe"))
startup.handle(.click(Point(220, 150), Point(284, 150)))
precondition(early.cleared == 1)
early.listed = true
startup.handle(.ready(window: 10, pid: 42))
startup.handle(.probe(origin))
precondition(early.applied == 2)
startup.handle(.cancel)
startup.handle(.ready(window: 7, pid: 42))
startup.handle(.probe(origin))
precondition(early.applied == 2)
print("PASS: missing startup metadata, wrong sender, later listing and conflicting owner")

let debugBackend = Fake()
var frames: [MeshDebug?] = []
let debugDriver = Driver("debug", debugBackend, automated: false, pid: 42, debug: true) {
    if case .debug(let frame) = $0 { frames.append(frame) }
}
debugDriver.handle(.ready(window: 10, pid: 42))
precondition(Jelly.links.count == 40 && frames[0]?.source.count == 25)
let grab = Point(230.5, 65)
debugDriver.handle(.press(origin, grab))
debugDriver.handle(.move(origin + Point(80, 0)))
debugDriver.tick(now: ProcessInfo.processInfo.systemUptime + Jelly.dt * 1.1)
let dragged = frames.last!!
precondition(dragged.source[dragged.pin!] == grab && dragged.displacement[dragged.pin!] == 0)
precondition(dragged.displacement.max()! > 10)
debugDriver.handle(.release)
precondition(frames.last!!.pin == nil)
debugDriver.handle(.toggleDebug)
precondition(frames.last! == nil)
let disabledCount = frames.count
debugDriver.handle(.probe(origin))
precondition(frames.count == disabledCount)
debugDriver.handle(.toggleDebug)
precondition(frames.last!!.displacement.max() == Jelly.testShift)
debugDriver.handle(.cancel)
precondition(frames.last!!.displacement.max() == 0)
let packet = try JSONEncoder().encode(Feedback.debug(dragged))
guard case .debug(let copy?) = try JSONDecoder().decode(Feedback.self, from: packet) else {
    fatalError("Missing companion overlay")
}
precondition(copy.source == dragged.source && copy.displacement == dragged.displacement && copy.pin == dragged.pin)
print("PASS: live mesh, pin, release, calibration, toggle, reset and companion feedback")

let receiver = Fake()
let renderer = OwnerRenderer(receiver, window: 10)
let otherOrigin = Point(375, -40)
let calibration = OwnerFrame(test.testVertices, origin: origin)
precondition(renderer.present(calibration, at: otherOrigin) == nil)
precondition(receiver.lastPayload == Jelly(origin: otherOrigin).testVertices)
precondition(receiver.warped && renderer.clear() != nil && !receiver.warped)
precondition(renderer.clear() == nil)
let truncated = OwnerFrame(Array(test.vertices.dropLast()), origin: origin)
precondition(truncated.vertices(at: otherOrigin) == nil)
receiver.error = 1000
guard case .presented(10, 0, _, 1000) = renderer.present(calibration, at: otherOrigin) else {
    fatalError("Missing owner error")
}
precondition(!receiver.warped)
print("PASS: owner-relative calibration, malformed frames, cleanup and backend failure")

let child = Process()
let stream = Pipe(), replies = Pipe()
child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
child.arguments = ["--mock-owner"]
child.standardInput = stream
child.standardOutput = replies
try child.run()
let observer = Fake()
let relay = Driver("relay", observer, automated: false, pid: 42, debug: true, cooperative: true) {
    send($0, to: stream.fileHandleForWriting)
}
relay.handle(.ready(window: 10, pid: 42))
relay.handle(.press(origin, grab))
let relayStart = ProcessInfo.processInfo.systemUptime
for i in 1...240 {
    if i <= 30 { relay.handle(.move(origin + Point(Double(i) * 4, 0))) }
    if i == 31 { relay.handle(.release) }
    relay.tick(now: relayStart + Double(i) * Jelly.dt)
}
relay.handle(.probe(origin))
relay.handle(.cancel)
try stream.fileHandleForWriting.close()
let responseData = replies.fileHandleForReading.readDataToEndOfFile()
child.waitUntilExit()
precondition(child.terminationStatus == 0 && observer.applied == 0 && observer.cleared == 0)
let results = try responseData.split(separator: 10).map { try JSONDecoder().decode(Input.self, from: $0) }
guard results.count == 2, case let .presented(10, count, peak, 0) = results[0],
      case .presented(10, 1, 64, 0) = results[1] else { fatalError("Missing motion or calibration report") }
precondition(count > 30 && peak > 5)
results.forEach(relay.handle)
print("PASS: two-process drag, bounce, clear, H and Esc with \(count) motion frames")

// Use a retained object to check the transaction lifetime and payload
// without sending commands to WindowServer.
final class Token {}
weak var lastToken: Token?
var encoded = 0, committed = 0
let transaction = WarpTransaction(create: { connection in
    guard connection == 12 else { return nil }
    let token = Token()
    lastToken = token
    return Unmanaged.passRetained(token).toOpaque()
}, encode: { tx, window, cols, rows, bytes in
    precondition(window == 10 && lastToken === Unmanaged<Token>.fromOpaque(tx).takeUnretainedValue())
    if let bytes {
        precondition(rows == 5 && cols == 5)
        precondition(bytes.load(fromByteOffset: 12 * 16, as: Vertex.self) == test.testVertices[12])
    } else {
        precondition(rows == 0 && cols == 0)
    }
    encoded += 1
}, commit: { _, flag in
    precondition(flag == 1 && lastToken != nil && encoded == committed + 1)
    committed += 1
})
precondition(test.testVertices.withUnsafeBytes { transaction.submit(12, 10, 5, $0.baseAddress) })
precondition(lastToken == nil)
precondition(transaction.submit(12, 10, 0, nil))
precondition(!transaction.submit(0, 10, 0, nil))
precondition(lastToken == nil && committed == 2)
print("PASS: mock transaction encode, commit, release, clear and failed creation")

// The move has to precede the mesh, or WindowServer carries the mesh too far.
var order: [String] = []
var placing = WarpTransaction(create: { _ in Unmanaged.passRetained(Token()).toOpaque() },
                              encode: { _, _, _, _, _ in order.append("warp") },
                              commit: { _, flag in order.append("commit \(flag)") })
precondition(!test.vertices.withUnsafeBytes { placing.place(12, 10, 5, $0.baseAddress, at: origin) })
placing.move = { _, window, point in
    precondition(window == 10 && point == CGPoint(x: origin.x, y: origin.y))
    order.append("move")
}
precondition(test.vertices.withUnsafeBytes { placing.place(12, 10, 5, $0.baseAddress, at: origin) })
precondition(order == ["move", "warp", "commit 0"])
print("PASS: an owned window moves and warps in one transaction, move first")

let pipe = Pipe()
var delivered = false
var announced = false
listen(pipe.fileHandleForReading, receive: { (value: Input) in
    if case let .ready(window, pid) = value { announced = window == 10 && pid == 42 }
    if case let .press(p, g) = value { delivered = announced && p == origin && g == end }
}, closed: {})
send(Input.ready(window: 10, pid: 42), to: pipe.fileHandleForWriting)
send(Input.press(origin, end), to: pipe.fileHandleForWriting)
RunLoop.main.run(until: Date().addingTimeInterval(0.2))
precondition(delivered, "Live pipe did not deliver an event before EOF")
try pipe.fileHandleForWriting.close()
print("PASS: companion pipe delivery before EOF")

let meter = WindowMetrics(now: 0)
for i in 1...60 {
    let now = Double(i) / 120
    let delay: Double? = i == 3 ? 0.002 : (i == 9 ? 0.008 : nil)
    meter.submitted(vertices: 25, movedAt: delay.map { now - $0 }, now: now)
    if i.isMultiple(of: 2), i < 60 { precondition(meter.draw(now: now) == nil) }
}
let active = meter.draw(now: 0.5)!
precondition(active.fps == 60 && active.meshHz == 120 && active.meshKBps == 48)
precondition(active.moves == 2 && abs(active.submitMS! - 5) < 0.0001)
let idle = meter.draw(now: 1.5)!
precondition(idle.fps == 1 && idle.meshHz == 0 && idle.meshKBps == 0 && idle.submitMS == nil)
print("PASS: elapsed draw and mesh rates, raw geometry throughput, mean move latency and idle reset")

let measurementStart = ProcessInfo.processInfo.systemUptime
let localMeter = WindowMetrics(now: measurementStart)
let remoteMeter = WindowMetrics(now: measurementStart)
let localBackend = Fake(), remoteBackend = Fake()
let remoteOwner = OwnerRenderer(remoteBackend, window: 10, metrics: remoteMeter)
let measured = Driver("measured", localBackend, automated: false, pid: 42) { _ in }
measured.metrics = localMeter
var timestamps: [Double?] = []
let forwarded = Driver("forwarded", Fake(), automated: false, pid: 42, cooperative: true) {
    let data = try! JSONEncoder().encode($0)
    if case .warp(let frame) = try! JSONDecoder().decode(Feedback.self, from: data) {
        if let frame { timestamps.append(frame.movedAt) }
        _ = remoteOwner.present(frame, at: origin)
    }
}
for d in [measured, forwarded] {
    d.handle(.ready(window: 10, pid: 42))
    d.handle(.press(origin, grab))
    d.handle(.move(origin, movedAt: measurementStart - 1))
    let newest = Input.move(origin + Point(60, 0), movedAt: measurementStart)
    d.handle(try JSONDecoder().decode(Input.self, from: JSONEncoder().encode(newest)))
    let clock = ProcessInfo.processInfo.systemUptime
    d.tick(now: clock + Jelly.dt * 1.2)
    d.tick(now: clock + Jelly.dt * 2.2)
    d.handle(.move(origin, movedAt: measurementStart))
    d.handle(.cancel)
    d.handle(.probe(origin))
    d.handle(.cancel)
}
precondition(timestamps == [measurementStart, nil, nil])
localBackend.error = 42
measured.handle(.probe(origin))
remoteBackend.error = 42
_ = remoteOwner.present(calibration, at: origin)
for m in [localMeter, remoteMeter] {
    let interval = m.draw(now: measurementStart + 1)!
    precondition(interval.meshHz == 3 && interval.moves == 1 && interval.submitMS != nil)
}
print("PASS: both owners count successful submissions once and discard stale or canceled move timestamps")

for args in [[], ["--demo"], ["--transaction"], ["--debug"]] {
    precondition(TargetMode(arguments: args) == .independent)
}
precondition(TargetMode(arguments: ["--demo", "--relay"]) == .relay)
precondition(TargetMode(arguments: ["--probe"]) == .relay)
precondition(TargetMode(arguments: ["--external", "--probe"]) == .external)
precondition(TargetMode(arguments: ["--investigate"]) == .external)
print("PASS: both interactive owners run locally, relay and external experiments stay separate")

import CoreMedia
import ScreenCaptureKit

let desktop = CGSize(width: 1440, height: 900)
precondition(PreviewLayout(content: .zero, screen: desktop) == nil)
let layout = PreviewLayout(content: CGSize(width: 1200, height: 800), screen: desktop)!
precondition(layout.size.height == 756 && layout.video.height == 724 && layout.video.width == 1086)
let sized = Point(layout.size.width, layout.size.height)
var liveMesh = Jelly(origin: origin, grab: Point(861, 615), extent: sized)
liveMesh.step(to: origin + Point(-120, 85))
precondition(liveMesh.rest.last == sized && liveMesh.rest[liveMesh.pin!] == Point(861, 615))
checkOrientation(liveMesh.vertices)
let copyBackend = Fake()
let copyDriver = Driver("preview", copyBackend, automated: false, pid: 42, extent: sized) { _ in }
copyDriver.handle(.ready(window: 10, pid: 42))
copyDriver.handle(.press(origin, Point(861, 615)))
copyDriver.handle(.move(origin + Point(-120, 85)))
copyDriver.tick(now: ProcessInfo.processInfo.systemUptime + Jelly.dt * 1.1)
precondition(copyBackend.lastPayload.last?.x == 1086 && copyBackend.lastPayload.last?.y == 756)
copyDriver.reset()
precondition(copyBackend.cleared == 1)
print("PASS: Finder preview sizing, full-size pin, warp extent and cleanup")

func syntheticFrame(_ time: UInt64, status: SCFrameStatus) throws -> CMSampleBuffer {
    var pixel: CVPixelBuffer?
    precondition(CVPixelBufferCreate(nil, 32, 16, kCVPixelFormatType_32BGRA, nil, &pixel) == kCVReturnSuccess)
    let format = try CMVideoFormatDescription(imageBuffer: pixel!)
    let timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
    let buffer = try CMSampleBuffer(imageBuffer: pixel!, formatDescription: format, sampleTiming: timing)
    let info = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: true)! as NSArray
    let fields = info[0] as! NSMutableDictionary
    fields[SCStreamFrameInfo.status.rawValue] = status.rawValue
    fields[SCStreamFrameInfo.displayTime.rawValue] = time
    return buffer
}
var acceptedTimes: [UInt64] = []
let sink = CaptureOutput { sample, timestamp in
    precondition(sample.sampleAttachments[0][.displayImmediately] as? Bool == true)
    acceptedTimes.append(timestamp!)
}
sink.accept(try syntheticFrame(1, status: .complete))
sink.accept(try syntheticFrame(2, status: .complete))
sink.accept(try syntheticFrame(3, status: .idle))
RunLoop.main.run(until: Date().addingTimeInterval(0.05))
precondition(acceptedTimes == [2])
sink.accept(try syntheticFrame(4, status: .complete))
RunLoop.main.run(until: Date().addingTimeInterval(0.05))
precondition(acceptedTimes == [2, 4])
print("PASS: latest complete image, original display timestamp and immediate rendering flag")

try testContacts()

testMotion()
testRegrab()
testFastDrags()
testResizeAndTilt()
testFingerTracker()
testTouch()
testTouchDriver()
testDetents()
testRawTouches()
testGravityFilter()

let pacing = PresentationTiming()
precondition(pacing.record(1) == nil && pacing.record(0) == nil)
for i in 1...59 { precondition(pacing.record(1 + Double(i)/120) == nil) }
let gaps = pacing.record(1 + 61.0/120)!
precondition(abs(gaps.median - 1000.0/120) < 0.001 && abs(gaps.p95 - gaps.median) < 0.001)
precondition(abs(gaps.longest - 2000.0/120) < 0.001 && gaps.missing == 1)
print("PASS: presentation intervals distinguish a long frame from normal refresh")
