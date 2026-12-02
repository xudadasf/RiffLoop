import CryptoKit
import Foundation

struct ReproductionEvent: Codable {
    let sequence: Int
    let date: Date
    let elapsed: Double
    let kind: String
    let name: String
    let details: [String: String]
    let state: [String: String]
}

/// Each append starts with a complete event, then stores only changed state fields.
/// A missing/torn line invalidates dependent deltas until the next complete event.
/// Incident archives and exported journals still contain full ReproductionEvents.
enum ReproductionCheckpoint {
    private struct Line: Codable {
        let sequence: Int
        let date: Date
        let elapsed: Double
        let kind: String
        let name: String
        let details: [String: String]
        let state: [String: String]
        let stateBaseSequence: Int?
        let removedStateKeys: [String]?
    }

    static func encode(_ events: [ReproductionEvent]) throws -> Data {
        var data = Data()
        var previous: ReproductionEvent?
        let encoder = JSONEncoder()
        for event in events {
            let changed = previous.map { old in event.state.filter { old.state[$0.key] != $0.value } } ?? event.state
            let removed = previous.map { old in old.state.keys.filter { event.state[$0] == nil } }
            let line = Line(sequence: event.sequence, date: event.date, elapsed: event.elapsed,
                kind: event.kind, name: event.name, details: event.details, state: changed,
                stateBaseSequence: previous?.sequence, removedStateKeys: removed?.isEmpty == false ? removed : nil)
            data.append(try encoder.encode(line)); data.append(10)
            previous = event
        }
        return data
    }

    static func decode(_ data: Data) -> (events: [ReproductionEvent], errors: Int) {
        var events: [ReproductionEvent] = []
        var previous: ReproductionEvent?
        var errors = 0
        for bytes in data.split(separator: 10) {
            do {
                let line = try JSONDecoder().decode(Line.self, from: Data(bytes))
                var state = line.state
                if let base = line.stateBaseSequence {
                    guard let old = previous, old.sequence == base else {
                        errors += 1; previous = nil; continue
                    }
                    state = old.state
                    for key in line.removedStateKeys ?? [] { state.removeValue(forKey: key) }
                    state.merge(line.state) { _, new in new }
                }
                let event = ReproductionEvent(sequence: line.sequence, date: line.date, elapsed: line.elapsed,
                    kind: line.kind, name: line.name, details: line.details, state: state)
                events.append(event); previous = event
            } catch { errors += 1; previous = nil }
        }
        return (events, errors)
    }
}

struct ReproductionMaterial: Codable {
    let id: String
    let name: String
    let role: String
    let originalPath: String
    var bytes: Int64 = 0
    var sha256: String?
    var snapshot: String?
    var status = "pending"
}

struct ReproductionSession: Codable, Identifiable {
    let id: String
    let started: Date
    var environment: [String: String]
    var materials: [ReproductionMaterial] = []
    var incidents = 0
    var droppedEvents = 0
    var recordingErrors = 0
    var lastSequence = 0
    var phase = "starting"
    var lastState: [String: String] = [:]
}

enum ReproductionReportResult: Equatable, Sendable {
    case recorded, partial, failed

    var message: String {
        switch self {
        case .recorded: "已标记异常，正在保留前后的操作、设置和最近练习现场。可在“异常记录”中查看和导出。"
        case .partial: "已标记异常，但部分现场信息超出大小限制，记录中已注明缺失项。可在“异常记录”中查看和导出。"
        case .failed: "异常记录未能写入，请稍后重试。"
        }
    }
}

/// Disk and hashing work never runs on the caller's (usually UI) thread.
/// A separate material queue prevents a large video copy from blocking the journal.
final class ReproductionStore: @unchecked Sendable {
    static let shared = ReproductionStore()
    let root: URL
    private let io = DispatchQueue(label: "riffloop.reproduction.journal", qos: .utility)
    private let materials = DispatchQueue(label: "riffloop.reproduction.materials", qos: .utility)
    private let exporter = DispatchQueue(label: "riffloop.reproduction.export", qos: .utility)
    private var session: ReproductionSession?
    private var context: [String: String] = [:]
    private var origin = ProcessInfo.processInfo.systemUptime
    private var buffer: [(event: ReproductionEvent, bytes: Int)] = []
    private var bufferBytes = 0
    private var lastCheckpoint = 0.0
    private var lastCheckpointSequence = 0
    private var checkpointStarted = 0.0
    private var recordingUntil = 0.0
    private var incidentMaterialNames = Set<String>()
    private var recentGPState: ReproductionEvent?
    private var recentPlayingGPState: ReproductionEvent?
    private var recentGPSyncState: ReproductionEvent?
    private var lastArchivedSequence = 0
    private var part = 0
    private var partBytes = 0
    private let partLimit: Int
    private let materialLimit: Int64
    private var reservedBytes: Int64 = 0
    private var captures: [String: String] = [:]
    private var loadedSnapshots: [String: (relative: String, bytes: Int64)] = [:] // material queue only
    private let uptimeClock: @Sendable () -> Double

    init(root: URL? = nil, partLimit: Int = 500_000, materialLimit: Int64 = 128_000_000,
         uptimeClock: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.root = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Reproduction", isDirectory: true)
        self.partLimit = partLimit
        self.materialLimit = materialLimit
        self.uptimeClock = uptimeClock
    }

    func start(environment: [String: String]) {
        io.async {
            guard self.session == nil else { return }
            do {
                try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
                var excluded = URLResourceValues()
                excluded.isExcludedFromBackup = true
                var root = self.root
                try root.setResourceValues(excluded)
                let previous = self.readSessions().first
                if let previous, previous.phase == "active" || previous.phase == "starting" {
                    let checkpointDirectory = self.directory(previous.id)
                    let files = (try? FileManager.default.contentsOfDirectory(at: checkpointDirectory, includingPropertiesForKeys: nil)) ?? []
                    var events: [Int: ReproductionEvent] = [:]
                    var recoveryErrors = 0
                    for file in files where file.lastPathComponent.hasPrefix("checkpoint") && file.pathExtension == "jsonl" {
                        let decoded = ReproductionCheckpoint.decode((try? Data(contentsOf: file)) ?? Data())
                        recoveryErrors += decoded.errors
                        for event in decoded.events { events[event.sequence] = event }
                    }
                    var recoveredData = Data()
                    for event in events.values.sorted(by: { $0.sequence < $1.sequence }) {
                        recoveredData.append(try JSONEncoder().encode(event)); recoveredData.append(10)
                    }
                    if !recoveredData.isEmpty {
                        try recoveredData.write(to: checkpointDirectory.appendingPathComponent("events-recovered.jsonl"), options: .atomic)
                    }
                    var recovered = previous
                    recovered.recordingErrors += recoveryErrors
                    if let latest = events.values.max(by: { $0.sequence < $1.sequence }) {
                        recovered.lastSequence = max(recovered.lastSequence, latest.sequence)
                        recovered.lastState = latest.state
                    }
                    recovered.incidents += 1
                    recovered.phase = "unfinished_unknown"
                    try JSONEncoder().encode(recovered).write(to: self.directory(previous.id).appendingPathComponent("manifest.json"), options: .atomic)
                }
                // Completed normal sessions contain only a tiny rolling checkpoint and need no history.
                for old in self.readSessions() where old.incidents == 0 {
                    try? FileManager.default.removeItem(at: self.directory(old.id))
                }
                self.origin = self.uptimeClock()
                let session = ReproductionSession(id: UUID().uuidString, started: Date(), environment: environment)
                self.session = session
                try FileManager.default.createDirectory(at: self.directory(session.id), withIntermediateDirectories: true)
                self.writeEvent("lifecycle", "session.start", [:])
                if let previous, previous.phase == "active" || previous.phase == "starting" {
                    self.writeEvent("incident", "previous_session_unfinished", [
                        "previousSession": previous.id,
                        "classification": "unknown: crash, force quit, termination or power loss; not proof of crash"
                    ])
                }
                // Keep three sessions; complete retained journals carry their own material copies.
                for old in self.readSessions().dropFirst(3) {
                    try? FileManager.default.removeItem(at: self.directory(old.id))
                }
            } catch { self.session?.recordingErrors += 1 }
        }
    }

    func update(_ state: [String: String]) {
        io.async { self.context.merge(state) { _, new in new } }
    }

    func record(_ kind: String = "action", _ name: String, _ details: [String: String] = [:]) {
        let date = Date()
        let uptime = uptimeClock()
        io.async { self.writeEvent(kind, name, details, date: date, uptime: uptime) }
    }

    /// A report made after leaving practice keeps the last observed GP state as
    /// historical evidence, with its original timestamp and exact load identity.
    func reportProblem(source: String) async -> ReproductionReportResult {
        let date = Date()
        let uptime = uptimeClock()
        return await withCheckedContinuation { continuation in
            io.async {
                guard let session = self.session else { continuation.resume(returning: .failed); return }
                let current = self.boundedReportState(self.context)
                var details = ["source": source, "reportedScreen": self.context["screen"] ?? "unknown"]
                if !current.omitted.isEmpty { details["omittedStateKeys"] = self.encoded(current.omitted) }
                if let state = self.recentGPState {
                    details["recentGPState"] = self.encoded(state)
                    if let file = state.state["gp.currentFileName"] {
                        details["file"] = (try? JSONDecoder().decode(String.self, from: Data(file.utf8))) ?? file
                    }
                }
                if let state = self.recentPlayingGPState { details["recentPlayingGPState"] = self.encoded(state) }
                if let state = self.recentGPSyncState, let recent = self.recentGPState,
                   self.sameGPIdentity(state.state, recent.state) { details["recentGPSyncState"] = self.encoded(state) }
                let partial = !current.omitted.isEmpty || self.recentGPState?.details["omittedStateKeys"] != nil
                    || self.recentPlayingGPState?.details["omittedStateKeys"] != nil
                    || (details["recentGPSyncState"] != nil && self.recentGPSyncState?.details["omittedStateKeys"] != nil)
                self.writeEvent("incident", "user.marked_problem", details, date: date, uptime: uptime, state: current.state)
                continuation.resume(returning: self.session?.recordingErrors == session.recordingErrors
                    ? (partial ? .partial : .recorded) : .failed)
            }
        }
    }

    /// Keep report snapshots below the journal's per-event limit, including
    /// JSON escaping. Oversized settings stay explicitly incomplete, never truncated JSON.
    private func boundedReportState(_ state: [String: String]) -> (state: [String: String], omitted: [String]) {
        let priority = ["screen", "panel", "gp.currentFileName", "gp.scoreLoadID", "gp.sourceDigest", "gp.loadID",
                        "gp.position", "gp.isPlaying", "gp.loopRange", "gp.stagesEnabled", "gp.stageIndex",
                        "gp.stageBpm", "gp.stageRemaining", "audioRoute", "audioOutputLatency", "audioSampleRate"]
        var result: [String: String] = [:], omitted: [String] = []
        var bytes = 2
        for key in priority + state.keys.filter({ !priority.contains($0) }).sorted() {
            guard let value = state[key] else { continue }
            let size = (try? JSONEncoder().encode([key: value]).count) ?? 32_001
            if bytes + size <= 32_000 { result[key] = value; bytes += size }
            else { omitted.append(key) }
        }
        return (result, omitted)
    }

    private func sameGPIdentity(_ first: [String: String], _ second: [String: String]) -> Bool {
        ["gp.currentFileName", "gp.scoreLoadID", "gp.sourceDigest"].allSatisfy { first[$0] == second[$0] }
    }

    func phase(_ phase: String) {
        io.async {
            self.session?.phase = phase
            self.writeEvent("lifecycle", "scene.\(phase)", [:])
        }
    }

    func encoded<Value: Encodable>(_ value: Value) -> String {
        guard let data = try? JSONEncoder().encode(value) else { return "<encoding failed>" }
        return String(decoding: data, as: UTF8.self)
    }

    /// Register a selected GP before synchronous file reading, so a read that hangs or fails
    /// leaves an explicit missing prerequisite, even if no bytes reach the player.
    func expectLoadedInput(_ url: URL, role: String) {
        io.async {
            guard self.session != nil else { return }
            var material = ReproductionMaterial(id: UUID().uuidString, name: url.lastPathComponent, role: role, originalPath: url.path)
            material.status = "waiting_for_loaded_bytes"
            self.session?.materials.append(material)
            self.writeEvent("material", "material.expected", ["materialID": material.id, "role": role, "file": material.name])
        }
    }

    /// Capture a separate copy, so later deletion/renaming does not silently change a replay.
    /// Over-budget, changed, or unreadable inputs are explicitly incomplete in the manifest.
    func capture(_ url: URL, role: String, loadedData: Data? = nil) {
        io.async {
            guard let sessionID = self.session?.id else { return }
            let attributes = try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            // Exact loaded GP bytes are hashed on the material queue; other inputs reuse only the same file revision.
            let revision = loadedData == nil ? "\(attributes?.fileSize ?? -1):\(attributes?.contentModificationDate?.timeIntervalSince1970 ?? -1)" : UUID().uuidString
            let key = "\(role):\(url.path):\(revision)"
            if let id = self.captures[key] {
                self.writeEvent("material", "material.reused", ["materialID": id, "role": role])
                return
            }
            let expected = loadedData == nil ? nil : self.session?.materials.last(where: {
                $0.role == role && $0.name == url.lastPathComponent && $0.status == "waiting_for_loaded_bytes"
            })
            let id = expected?.id ?? UUID().uuidString
            self.captures[key] = id
            if expected == nil { self.session?.materials.append(ReproductionMaterial(id: id, name: url.lastPathComponent, role: role, originalPath: url.path)) }
            if let index = self.session?.materials.firstIndex(where: { $0.id == id }) { self.session?.materials[index].status = "pending" }
            self.writeEvent("material", "material.requested", ["materialID": id, "role": role, "file": url.lastPathComponent])
            self.materials.async {
                var material = ReproductionMaterial(id: id, name: url.lastPathComponent, role: role, originalPath: url.path)
                do {
                    material.bytes = Int64(loadedData?.count ?? attributes?.fileSize ?? 0)
                    material.sha256 = try loadedData.map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() } ?? Self.hash(url)
                    material.status = "referenced: snapshot only on anomaly"
                } catch { material.status = "reference_failed: \(error.localizedDescription)" }
                self.finishCapture(material, sessionID: sessionID)
            }
        }
    }

    private func finishCapture(_ material: ReproductionMaterial, sessionID: String) {
        io.async {
            guard self.session?.id == sessionID,
                  let index = self.session?.materials.firstIndex(where: { $0.id == material.id }) else { return }
            self.session?.materials[index] = material
            self.writeEvent("material", "material.finished", ["materialID": material.id, "status": material.status])
            if material.snapshot == nil && material.status.hasPrefix("referenced:") && self.incidentMaterialNames.contains(material.name) {
                self.snapshotMaterial(material, sessionID: sessionID)
            }
        }
    }

    private func snapshotMaterial(_ reference: ReproductionMaterial, sessionID: String) {
        guard let index = session?.materials.firstIndex(where: { $0.id == reference.id }),
              session?.materials[index].status.hasPrefix("referenced:") == true else { return }
        session?.materials[index].status = "snapshot_pending"
        materials.async {
            var material = reference
            do {
                if let hash = reference.sha256, let existing = self.loadedSnapshots[hash] {
                    material.snapshot = existing.relative; material.status = "captured"
                } else if material.bytes > self.materialLimit - self.reservedBytes {
                    material.status = "omitted: anomaly material budget exceeded; original file required"
                } else {
                    let relative = "materials/\(material.id)/\(material.name)"
                    let target = self.directory(sessionID).appendingPathComponent(relative)
                    try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try FileManager.default.copyItem(at: URL(fileURLWithPath: material.originalPath), to: target)
                    let copiedHash = try Self.hash(target)
                    self.reservedBytes += material.bytes
                    material.snapshot = relative
                    material.status = copiedHash == reference.sha256 ? "captured" : "source_changed: loaded hash differs from snapshot"
                    if material.status == "captured" { self.loadedSnapshots[copiedHash] = (relative, material.bytes) }
                }
            } catch { material.status = "snapshot_failed: \(error.localizedDescription)" }
            self.finishCapture(material, sessionID: sessionID)
        }
    }

    static func hash(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let block = try handle.read(upToCount: 1_048_576), !block.isEmpty { hash.update(data: block) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func directory(_ id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }

    private func writeEvent(_ kind: String, _ name: String, _ details: [String: String], date: Date = Date(), uptime capturedUptime: Double? = nil,
                            state reportState: [String: String]? = nil) {
        let uptime = capturedUptime ?? uptimeClock()
        guard var current = session else { return }
        current.lastSequence += 1
        current.lastState = context
        if kind == "incident" { current.incidents += 1 }
        var event = ReproductionEvent(sequence: current.lastSequence, date: date, elapsed: max(0, uptime - origin),
            kind: kind, name: name, details: details, state: reportState ?? context)
        if name == "gp.state", let file = context["gp.currentFileName"], file != "null", !file.isEmpty,
           let load = context["gp.scoreLoadID"], !load.isEmpty {
            if let previous = recentGPState, !sameGPIdentity(previous.state, context) {
                recentPlayingGPState = nil
            }
            if let sync = recentGPSyncState, !sameGPIdentity(sync.state, context) { recentGPSyncState = nil }
            let retained = boundedReportState(context.filter {
                    $0.key.hasPrefix("gp.") || $0.key.hasPrefix("audio") || ["screen", "panel", "orientation", "thermal"].contains($0.key)
                })
            let snapshot = ReproductionEvent(sequence: event.sequence, date: event.date, elapsed: event.elapsed,
                kind: kind, name: name, details: retained.omitted.isEmpty ? [:] : ["omittedStateKeys": encoded(retained.omitted)],
                state: retained.state)
            recentGPState = snapshot
            if context["gp.isPlaying"] == "true" { recentPlayingGPState = snapshot }
        }
        if name == "gp.bridge.reproductionSync", let body = details["body"],
           let json = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any],
           let load = json["scoreLoadID"] as? String, !load.isEmpty, load == context["gp.scoreLoadID"] {
            let identity = context.filter { ["gp.currentFileName", "gp.scoreLoadID", "gp.sourceDigest"].contains($0.key) }
            let snapshot = ReproductionEvent(sequence: event.sequence, date: event.date, elapsed: event.elapsed,
                kind: kind, name: name, details: details, state: identity)
            recentGPSyncState = ((try? JSONEncoder().encode(snapshot).count) ?? 32_001) <= 32_000 ? snapshot
                : ReproductionEvent(sequence: event.sequence, date: event.date, elapsed: event.elapsed,
                    kind: kind, name: name, details: ["omittedStateKeys": encoded(["body"])], state: identity)
        }
        var bytes = (try? JSONEncoder().encode(event).count) ?? 0
        if bytes > 256_000 {
            current.recordingErrors += 1
            event = ReproductionEvent(sequence: event.sequence, date: event.date, elapsed: event.elapsed,
                kind: event.kind, name: "recording.oversized_event", details: ["originalName": name, "bytes": String(bytes)], state: [:])
            bytes = (try? JSONEncoder().encode(event).count) ?? 0
        }
        buffer.append((event, bytes)); bufferBytes += bytes
        while buffer.count > 1 && (bufferBytes > 512_000 || event.elapsed - buffer[0].event.elapsed > 60) {
            bufferBytes -= buffer.removeFirst().bytes
        }
        session = current
        if kind == "incident" {
            // Keep a small index even when detailed prelude/aftermath parts rotate.
            // It is explicitly an index, not a complete replay of an evicted incident.
            let indexURL = directory(current.id).appendingPathComponent("incident-index.json")
            do {
                var index = (try? JSONDecoder().decode([ReproductionEvent].self, from: Data(contentsOf: indexURL))) ?? []
                let shortDetails = details.mapValues { String($0.prefix(2_000)) }
                let state = event.state.filter { $0.key.hasSuffix("FileName") || $0.key == "audioRoute" || $0.key == "gp.position" }
                index.append(ReproductionEvent(sequence: event.sequence, date: event.date, elapsed: event.elapsed,
                    kind: kind, name: name, details: shortDetails, state: state))
                index = Array(index.suffix(64))
                var data = try JSONEncoder().encode(index)
                while data.count > 128_000 && index.count > 1 {
                    index.removeFirst(); data = try JSONEncoder().encode(index)
                }
                try data.write(to: indexURL, options: .atomic)
            } catch { session?.recordingErrors += 1 }
            recordingUntil = uptime + 15
            // Flush the prelude once, then append only the 15-second aftermath.
            for item in buffer where item.event.sequence > lastArchivedSequence { persistEvent(item.event) }
            let relevantNames = Set(buffer.flatMap { item in
                Array(item.event.details.filter { $0.key == "file" || $0.key == "fileName" }.values)
                + item.event.state.filter { $0.key.hasSuffix("FileName") }.values.map {
                    (try? JSONDecoder().decode(String.self, from: Data($0.utf8))) ?? $0
                }
            })
            incidentMaterialNames.formUnion(relevantNames)
            for material in session?.materials ?? [] where relevantNames.contains(material.name) {
                snapshotMaterial(material, sessionID: current.id)
            }
        } else if uptime < recordingUntil {
            persistEvent(event)
        }
        // Normal activity is batched; lifecycle transitions/incidents still flush immediately.
        // Delta states avoid re-writing all player settings with every position sample.
        if kind == "incident" || kind == "lifecycle" || uptime - lastCheckpoint >= 15 {
            do {
                let folder = directory(current.id)
                let checkpoint = folder.appendingPathComponent("checkpoint.jsonl")
                let previous = folder.appendingPathComponent("checkpoint-1.jsonl")
                let older = folder.appendingPathComponent("checkpoint-2.jsonl")
                let pending = buffer.filter { $0.event.sequence > max(lastCheckpointSequence, lastArchivedSequence) }.map(\.event)
                let data = try ReproductionCheckpoint.encode(pending)
                let bytes = (try? checkpoint.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                if kind == "incident" {
                    // These steps have just been archived with the incident.
                    for file in [checkpoint, previous, older] { if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) } }
                    checkpointStarted = uptime
                } else if bytes + data.count > 170_000 || uptime - checkpointStarted >= 20 {
                    if FileManager.default.fileExists(atPath: older.path) { try FileManager.default.removeItem(at: older) }
                    if FileManager.default.fileExists(atPath: previous.path) { try FileManager.default.moveItem(at: previous, to: older) }
                    if FileManager.default.fileExists(atPath: checkpoint.path) { try FileManager.default.moveItem(at: checkpoint, to: previous) }
                    checkpointStarted = uptime
                }
                if !FileManager.default.fileExists(atPath: checkpoint.path) { try Data().write(to: checkpoint) }
                if !data.isEmpty {
                    let handle = try FileHandle(forWritingTo: checkpoint)
                    defer { try? handle.close() }
                    try handle.seekToEnd(); try handle.write(contentsOf: data)
                }
                try JSONEncoder().encode(session).write(to: folder.appendingPathComponent("manifest.json"), options: .atomic)
                lastCheckpoint = uptime
                lastCheckpointSequence = event.sequence
            } catch { session?.recordingErrors += 1 }
        }
    }

    private func persistEvent(_ event: ReproductionEvent) {
        guard var current = session else { return }
        do {
            var data = try JSONEncoder().encode(event)
            if data.count > partLimit {
                current.droppedEvents += 1
                data = try JSONEncoder().encode(ReproductionEvent(sequence: event.sequence, date: event.date, elapsed: event.elapsed,
                    kind: "incident", name: "recording.oversized_event", details: ["originalName": event.name, "bytes": String(data.count)], state: [:]))
            }
            data.append(10)
            if partBytes + data.count > partLimit {
                part += 1; partBytes = 0
                if part >= 4 {
                    let old = directory(current.id).appendingPathComponent("events-\(part - 4).jsonl")
                    if let bytes = try? Data(contentsOf: old) { current.droppedEvents += bytes.filter { $0 == 10 }.count }
                    try? FileManager.default.removeItem(at: old)
                }
            }
            let file = directory(current.id).appendingPathComponent("events-\(part).jsonl")
            if !FileManager.default.fileExists(atPath: file.path) { try Data().write(to: file) }
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.seekToEnd(); try handle.write(contentsOf: data)
            if event.kind == "incident" { try handle.synchronize() }
            partBytes += data.count
            lastArchivedSequence = event.sequence
        } catch { current.recordingErrors += 1 }
        session = current
    }

    func saveSystemReport(_ data: Data) {
        io.async {
            guard let id = self.session?.id else { return }
            do {
                // MetricKit may redeliver old payloads on every launch. Do not turn normal
                // launches into fresh incidents or evict the original reproduction session.
                let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                let seenURL = self.root.appendingPathComponent("seen-system-reports.json")
                var seen = (try? JSONDecoder().decode([String].self, from: Data(contentsOf: seenURL))) ?? []
                guard !seen.contains(digest) else { return }
                let name = "metrickit-\(digest).json"
                try data.write(to: self.directory(id).appendingPathComponent(name), options: .atomic)
                seen.append(digest)
                try JSONEncoder().encode(Array(seen.suffix(128))).write(to: seenURL, options: .atomic)
                self.writeEvent("incident", "system.diagnostic_received", ["file": name,
                    "note": "System delivery may describe an earlier session; correlate payload timestamps."])
            } catch { self.writeEvent("incident", "system.diagnostic_write_failed", ["error": error.localizedDescription]) }
        }
    }

    func sessions() async -> [ReproductionSession] {
        await withCheckedContinuation { continuation in
            io.async {
                var list = self.readSessions().filter { $0.id != self.session?.id }
                if let current = self.session { list.insert(current, at: 0) }
                continuation.resume(returning: list)
            }
        }
    }

    private func readSessions() -> [ReproductionSession] {
        let children = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return children.compactMap { url in
            guard let data = try? Data(contentsOf: url.appendingPathComponent("manifest.json")) else { return nil }
            return try? JSONDecoder().decode(ReproductionSession.self, from: data)
        }.sorted { $0.started > $1.started }
    }

    func export(_ id: String) async throws -> URL {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            io.async {
                if self.session?.id == id { self.writeEvent("incident", "user.export_requested", [:]) }
                c.resume()
            }
        }
        // Drain capture requests first, then copies, then manifest updates, without blocking UI.
        for _ in 0..<2 {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in io.async { c.resume() } }
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in materials.async { c.resume() } }
        }
        return try await withCheckedThrowingContinuation { continuation in
            io.async {
                let staging = FileManager.default.temporaryDirectory.appendingPathComponent("repro-\(UUID().uuidString)", isDirectory: true)
                do {
                    guard self.readSessions().contains(where: { $0.id == id }) else { throw CocoaError(.fileNoSuchFile) }
                    try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
                    // Only freeze small journal/manifest files under the journal queue. Material copies and ZIP compression run independently.
                    for file in try FileManager.default.contentsOfDirectory(at: self.directory(id), includingPropertiesForKeys: nil) where file.lastPathComponent != "materials" {
                        try FileManager.default.copyItem(at: file, to: staging.appendingPathComponent(file.lastPathComponent))
                    }
                    self.exporter.async {
                        do { continuation.resume(returning: try self.makeExport(id, staging: staging)) }
                        catch { continuation.resume(throwing: error) }
                    }
                } catch {
                    try? FileManager.default.removeItem(at: staging)
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func makeExport(_ id: String, staging: URL) throws -> URL {
        let fm = FileManager.default
        defer { try? fm.removeItem(at: staging) }
        var manifest = try JSONDecoder().decode(ReproductionSession.self, from: Data(contentsOf: staging.appendingPathComponent("manifest.json")))
        // Expand only the staging copies so external tools never mistake deltas for full state.
        for file in try fm.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil)
            where file.lastPathComponent.hasPrefix("checkpoint") && file.pathExtension == "jsonl" {
            let decoded = ReproductionCheckpoint.decode(try Data(contentsOf: file))
            manifest.recordingErrors += decoded.errors
            var canonical = Data()
            for event in decoded.events { canonical.append(try JSONEncoder().encode(event)); canonical.append(10) }
            try canonical.write(to: file, options: .atomic)
        }
        var events: [ReproductionEvent] = []
        for file in try fm.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil)
            where file.lastPathComponent.hasPrefix("events-") && file.pathExtension == "jsonl" {
            for line in try Data(contentsOf: file).split(separator: 0x0a) {
                do { events.append(try JSONDecoder().decode(ReproductionEvent.self, from: Data(line))) }
                catch { manifest.recordingErrors += 1 }
            }
        }
        events.sort { $0.sequence < $1.sequence }
        // A killed process may leave a partial line or a journal/manifest mismatch.
        // Preserve the original files, but never silently label this export complete.
        if events.isEmpty {
            manifest.recordingErrors += 1
        }
        let relevantNames = Set(events.flatMap { event in
            Array(event.details.filter { $0.key == "file" || $0.key == "fileName" }.values)
            + event.state.filter { $0.key.hasSuffix("FileName") }.values.map {
                (try? JSONDecoder().decode(String.self, from: Data($0.utf8))) ?? $0
            }
        })
        manifest.materials = manifest.materials.filter { relevantNames.contains($0.name) || $0.snapshot != nil }
        var exportBytes: Int64 = 0
        var exportedHashes: [String: String] = [:]
        for index in manifest.materials.indices {
            var material = manifest.materials[index]
            if let hash = material.sha256, let shared = exportedHashes[hash] {
                material.snapshot = shared; material.status = "captured"
            } else if material.bytes > materialLimit - exportBytes {
                material.snapshot = nil; material.status = "omitted: anomaly material budget exceeded"
            } else if let hash = material.sha256 {
                let relative = material.snapshot ?? "materials/\(material.id)/\(material.name)"
                let target = staging.appendingPathComponent(relative)
                let source = material.snapshot.map { directory(id).appendingPathComponent($0) } ?? URL(fileURLWithPath: material.originalPath)
                do {
                    try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if !fm.fileExists(atPath: target.path) { try fm.copyItem(at: source, to: target) }
                    material.snapshot = relative
                    exportBytes += material.bytes
                    material.status = try Self.hash(target) == hash ? "captured" : "source_changed: loaded hash differs from snapshot"
                    if material.status == "captured" { exportedHashes[hash] = relative }
                } catch { material.status = "snapshot_failed: \(error.localizedDescription)" }
            }
            manifest.materials[index] = material
        }
        try JSONEncoder().encode(manifest).write(to: staging.appendingPathComponent("manifest.json"), options: .atomic)
        let incomplete = manifest.materials.filter { $0.status != "captured" }
        var text = "# RiffLoop 异常复现包\n\n会话：\(id)\n版本：\(manifest.environment["version"] ?? "unknown")\n"
        text += "\n素材检查：\(incomplete.isEmpty ? "已收集素材校验通过" : "不完整，见 manifest.json 的 materials.status")"
        text += "\n轮转丢弃事件：\(manifest.droppedEvents)；记录错误：\(manifest.recordingErrors)\n"
        text += "\n手动报告的 recentGPState / recentPlayingGPState / recentGPSyncState 是带原始时间、载入 ID 和素材 SHA256 的历史快照，不代表报告时仍在播放。omittedStateKeys 列出的信息因大小限制未完整收集；报告前超过保留窗口的操作不能从快照还原。\n"
        text += "\n## 重放方法\n\n只保留异常前最多 60 秒（最多 512 KB）及异常后 15 秒；sequence 的间隔可能是正常片段被省略。\n\n1. 使用 environment 中同版本的 App 和尽量相同的系统、屏幕及音频路由。\n2. 把 materials 中素材导入对应文件库，按 SHA256 核对，恢复首次动作的 state/profile 设置。\n3. 按下表顺序操作，elapsed 秒保留相对间隔；对照 result/event 确认结果。\n4. 在 incident 或有 begin 没有 result 的位置重点重复，系统报告按内部时间戳关联。\n\n这是可核对的人工重放步骤，不是自动执行脚本。系统调度、后台中断和线程竞争可能无法每次重现。音频硬件、未完成的操作、素材缺失、日志轮转或输入采样会降低复现完整度。\n\n## 操作与结果\n\n"
        for event in events {
            text += String(format: "[%06d +%.3fs] %@ %@\n", event.sequence, event.elapsed, event.kind, event.name)
            text += "参数：\(encoded(event.details))\n状态：\(encoded(event.state))\n\n"
        }
        try text.write(to: staging.appendingPathComponent("重放步骤.txt"), atomically: true, encoding: .utf8)
        let exports = fm.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("异常复现包", isDirectory: true)
        try fm.createDirectory(at: exports, withIntermediateDirectories: true)
        let output = exports.appendingPathComponent("RiffLoop-\(id).zip")
        var coordinationError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: staging, options: .forUploading, error: &coordinationError) { archive in
            do {
                if fm.fileExists(atPath: output.path) { try fm.removeItem(at: output) }
                try fm.copyItem(at: archive, to: output)
            } catch { copyError = error }
        }
        if let error = coordinationError { throw error }
        if let error = copyError { throw error }
        guard fm.fileExists(atPath: output.path) else { throw CocoaError(.fileWriteUnknown) }
        return output
    }
}
