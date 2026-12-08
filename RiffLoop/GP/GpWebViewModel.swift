import Combine
import CryptoKit
import Foundation
import AVFoundation
import UIKit
import WebKit

@MainActor
final class GpWebViewModel: ObservableObject {
    @Published private(set) var rendererReady = false
    @Published private(set) var playerReady = false
    @Published private(set) var score: GpScoreMetadata?
    @Published private(set) var loadPhase: GpLoadPhase?
    @Published private(set) var renderMetrics: GpRenderMetrics?
    @Published private(set) var position = GpPlaybackPosition(
        currentTime: 0,
        totalTime: 0,
        currentTick: 0,
        endTick: 0
    )
    @Published private(set) var isPlaying = false {
        didSet {
            if !isPlaying && gpStagesEnabled { gpProgress.setPlaying(false, now: ProcessInfo.processInfo.systemUptime) }
            if !isPlaying && !gpPlayRequestPending { systemAlertPreference.end() }
        }
    }
    @Published private(set) var isStandaloneMetronomePlaying = false
    @Published private(set) var standaloneBpm = 120.0
    @Published private(set) var standaloneBeatsPerMeasure = 4
    @Published private(set) var standaloneVolume = 1.0
    @Published private(set) var standaloneSubdivisionFactor = 1
    @Published private(set) var standaloneBeatAccents: [GpBeatAccent] = [.strong, .normal, .normal, .normal]
    @Published private(set) var gpStages = TempoStagePlan.initial(bpm: 120, unit: .loops)
    @Published private(set) var standaloneStages = TempoStagePlan.initial(bpm: 120, unit: .seconds)
    @Published private(set) var gpStagesEnabled = false
    @Published private(set) var standaloneStagesEnabled = false
    @Published private(set) var gpProgress = LoopStageProgress()
    // WebKit can deliver a queued playing/count-in receipt after native audio has been interrupted.
    private var gpPausedForAudioInterruption = false
    private var gpPlayRequestID: String?
    // Disable stage selection between a Play command and WebKit's state acknowledgement.
    @Published private var gpPlayRequestPending = false {
        didSet {
            if !gpPlayRequestPending && !isPlaying { systemAlertPreference.end() }
        }
    }
    @Published private(set) var standaloneGap = MetronomeGapPattern()
    // When both ladders are armed, a pause keeps the last transport's readout on the deck.
    private var lastStageTransport: TempoStageTransport = .gp
    private var hasGpPlan = false
    private var hasStandalonePlan = false
    private var gpRangeStartTempo: Double?
    private var gapFirstMeasure: Int64 = 0
    private var standaloneStageOffset = 0.0
    private var standaloneStageAnchor: TransportAnchor?
    private var standaloneSchedule: MetronomeStageSchedule?
    // A pending selection is resolved again at Play if meter/subdivision changed while paused.
    private var standalonePreparedStage: Int?
    private let standaloneMetronome = MetronomeEngine()
    @Published private(set) var selectedBar: GpBarHit?
    @Published private(set) var loopRange: GpLoopBarRange?
    @Published private(set) var loopPreview: GpLoopBarRange?
    @Published private(set) var loopSelectionMessage: String?
    @Published private(set) var scoreZoom = 1.0
    @Published private(set) var playbackSpeed = 1.0
    @Published private(set) var baseBpm = 120.0
    @Published private(set) var displayedTrack = 0
    @Published private(set) var mutedTracks = Set<Int>()
    @Published private(set) var soloTrack: Int?
    @Published private(set) var trackVolumes: [Int: Double] = [:]
    @Published private(set) var trackTimbres: [Int: Int] = [:]
    @Published private(set) var masterVolume = 0.75
    @Published private(set) var backingVolume = 0.75
    @Published private(set) var synthEnabled = true
    @Published private(set) var backingEnabled = true
    @Published private(set) var metronomeEnabled = false
    @Published private(set) var metronomeVolume = 0.0
    @Published private(set) var countInAccents = defaultGpBeatAccents(beatsPerMeasure: 4)
    @Published private(set) var countInEnabled = false
    var countInVolume: Double { metronomeVolume }
    @Published private(set) var metronomeSubdivisionFactor = 1
    @Published private(set) var beatAccents = defaultGpBeatAccents(beatsPerMeasure: 4)
    @Published private(set) var rangeLoopingEnabled = true
    @Published private(set) var wholeSongLoopingEnabled = false
    @Published private(set) var loopCountInEnabled = false
    @Published private(set) var speedLadderEnabled = false
    @Published private(set) var speedLadderTarget = 1.0
    @Published private(set) var loopsPerSpeedStep = 3
    @Published private(set) var speedLadderStep = 0.05
    @Published private(set) var completedLoops = 0
    @Published private(set) var sessionPracticeMilliseconds: Int64 = 0
    @Published private(set) var totalPracticeMilliseconds: Int64 = 0
    @Published private(set) var totalCompletedLoops = 0
    @Published private(set) var highestPracticeSpeed = 1.0
    @Published private(set) var errorMessage: String?
    @Published private(set) var backingDiagnosticLines: [String] = []
    @Published private(set) var backingProbeDiagnostic: String?

    var currentSpeedLadderRound: Int {
        speedLadderRoundInProgress(
            completedLoops: completedLoops,
            loopsPerStep: loopsPerSpeedStep
        )
    }

    var originalBaseBpm: Double {
        guard let bpm = score?.initialBpm, bpm.isFinite, bpm > 0 else { return 120 }
        return bpm
    }

    var customBpmRange: ClosedRange<Double> {
        gpCustomBaseBpmRange(originalBpm: originalBaseBpm)
    }

    var practiceSpeedRange: ClosedRange<Double> {
        gpPracticeSpeedRange(originalBpm: originalBaseBpm, baseBpm: baseBpm)
    }

    var practiceStartBpm: Double { baseBpm * playbackSpeed }

    func setPracticeStartBpm(_ bpm: Double) {
        guard !isRecoveringPractice else { return }
        guard bpm.isFinite else { return }
        playbackSpeed = 1
        setBaseBpm(bpm)
        if speedLadderEnabled { speedLadderBaseSpeed = 1 }
        speedLadderTarget = min(practiceSpeedRange.upperBound, max(speedLadderTarget, 1))
        saveProfile()
    }

    var stageBpmRange: ClosedRange<Int> {
        let range = gpCustomBaseBpmRange(originalBpm: gpRangeStartTempo ?? originalBaseBpm)
        return Int(range.lowerBound)...Int(range.upperBound)
    }

    var deckStageTransport: TempoStageTransport? {
        if isStandaloneMetronomePlaying { return standaloneStagesEnabled ? .standalone : nil }
        if isPlaying { return gpStagesEnabled ? .gp : nil }
        if lastStageTransport == .standalone && standaloneStagesEnabled { return .standalone }
        if gpStagesEnabled { return .gp }
        return standaloneStagesEnabled ? .standalone : nil
    }

    func stageReadout(for transport: TempoStageTransport) -> TempoStageReadout {
        switch transport {
        case .gp: return gpProgress.readout(in: gpStages, now: ProcessInfo.processInfo.systemUptime)
        case .standalone:
            let position = standaloneSchedule?.position(at: standaloneElapsed)
            return TempoStageReadout(plan: standaloneStages, index: position?.stage ?? 0,
                                     secondsPlayed: position?.elapsedInStage ?? 0)
        }
    }

    var gpStageSummary: String { stageReadout(for: .gp).stageLabel }
    var isRecoveringPractice: Bool {
        recoveryTask != nil || pendingGpRecovery != nil || (recoveryAttempts > 0 && !playerReady)
    }

    func canSelectStage(for transport: TempoStageTransport) -> Bool {
        guard !isPlaying, !isStandaloneMetronomePlaying, !gpPlayRequestPending,
              !loopSelection.isDragging, !isRecoveringPractice else { return false }
        switch transport {
        case .gp: return gpStagesEnabled && rangeLoopingEnabled && loopRange != nil
        case .standalone: return standaloneStagesEnabled
        }
    }

    /// Selecting prepares a full stage without starting audio or the countdown.
    /// An ordinary pause/resume, with no selection, keeps its existing progress.
    func selectStage(_ index: Int, for transport: TempoStageTransport) {
        guard canSelectStage(for: transport) else { return }
        switch transport {
        case .gp:
            guard gpProgress.start(at: index, in: gpStages), let range = loopRange else { return }
            interruptionRecovery.cancel()
            lastStageTransport = .gp
            seek(to: range.startTick, userInitiated: true)
            applyEffectivePlaybackSpeed()
        case .standalone:
            guard standaloneStages.stages.indices.contains(index) else { return }
            let schedule = MetronomeStageSchedule(plan: standaloneStages,
                beats: standaloneBeatsPerMeasure, subdivisions: standaloneSubdivisionFactor)
            guard let start = schedule.start(of: index) else { return }
            objectWillChange.send()
            interruptionRecovery.cancel()
            standalonePreparedStage = index
            standaloneSchedule = schedule
            standaloneStageAnchor = nil
            standaloneStageOffset = start.start
            gapFirstMeasure = start.firstEvent / Int64(standaloneBeatsPerMeasure * standaloneSubdivisionFactor)
            lastStageTransport = .standalone
        }
        ReproductionStore.shared.record("action", "gp.select_stage", [
            "transport": transport == .gp ? "gp" : "standalone", "stage": String(index + 1)
        ])
    }

    func setGpStagesEnabled(_ enabled: Bool) {
        if pendingGpRecovery?.snapshot.stagesEnabled != enabled { pendingGpRecovery = nil }
        guard enabled != gpStagesEnabled, !enabled || (rangeLoopingEnabled && loopRange != nil) else { return }
        reproductionSnapshot()
        let operation = ReproductionRecorder.shared.begin("gp.setGpStagesEnabled", details: ["enabled": String(enabled)])
        defer {
            reproductionSnapshot()
            ReproductionRecorder.shared.end(operation, result: "applied")
        }
        if enabled && speedLadderEnabled { restoreSpeedBeforeLadder(reason: "custom_stages_enabled") }
        if enabled { hasGpPlan = true; lastStageTransport = .gp }
        gpStagesEnabled = enabled
        restartGpStages()
        saveProfile()
    }

    func setGpStages(_ plan: TempoStagePlan) {
        guard plan.valid(in: stageBpmRange, timedOnly: false), plan != gpStages else { return }
        pendingGpRecovery = nil
        gpProgress = LoopStageProgress()
        gpStages = plan
        hasGpPlan = true
        if gpStagesEnabled { restartGpStages() }
        saveProfile()
    }

    private func restartGpStages() {
        gpProgress = LoopStageProgress()
        if gpStagesEnabled {
            if isPlaying { pause() }
            if let range = loopRange { seek(to: range.startTick) }
        }
        applyEffectivePlaybackSpeed()
    }

    private var playbackBaseBpm: Double {
        gpStagesEnabled ? Double(gpStages.stages[gpProgress.index].bpm) : baseBpm
    }

    var currentBpm: Double {
        gpScaledCurrentBpm(
            originalTempo: position.originalTempo ?? originalBaseBpm,
            originalBaseBpm: gpStagesEnabled ? (gpRangeStartTempo ?? originalBaseBpm) : originalBaseBpm,
            baseBpm: playbackBaseBpm,
            practiceMultiplier: gpStagesEnabled ? 1 : playbackSpeed
        )
    }

    private var effectivePlaybackSpeed: Double {
        gpEffectivePlaybackSpeed(
            originalBaseBpm: gpStagesEnabled ? (gpRangeStartTempo ?? originalBaseBpm) : originalBaseBpm,
            baseBpm: playbackBaseBpm,
            practiceMultiplier: gpStagesEnabled ? 1 : playbackSpeed
        )
    }

    private var reproductionLoad: String?
    private(set) var scoreLoadID: String?
    private weak var webView: WKWebView?
    private var pendingScoreData: Data?
    private var scoreTransfer: Task<Void, Never>?
    private var backingTransfer: Task<Void, Never>?
    private var playerReadyAfterBacking = false
    private var didSendSoundFont = false
    private var loopSelection = GpLoopSelectionStateMachine()
    private let settingsStore: FilePracticeSettingsStore
    private var currentFileName: String?
    private var pendingProfile = GpPracticeProfile()
    private var didApplyPendingProfile = false
    private var playbackStartedAt: Date?
    private var pendingResumeTick: Double?
    private var resumeAwaitingPosition: Double?
    private var lastProfileSaveDate = Date.distantPast
    private let nativeBackingPlayer = GpNativeBackingPlayer()
    private var nativeBackingPlaybackRequested = false
    private var nativeBackingStarted = false
    private var nativeBackingAnchorMilliseconds = 0.0
    private var nativeBackingSyncPoints: [GpBackingSyncPoint] = []
    private var speedLadderBaseSpeed: Double?
    private let interruptionRecovery = AudioInterruptionRecovery()
    private let systemAlertPreference = GpSystemAlertPreference()
    private var audioObservers = Set<AnyCancellable>()
    private var recoveryAttempts = 0
    private var recoveryTask: Task<Void, Never>?
    private var currentScoreDigest: SHA256.Digest?
    // Automatic recovery may retain transient practice state; opening a file never does.
    private struct GpRecoverySnapshot {
        let fileName: String
        let metadata: GpScoreMetadata
        let scoreDigest: SHA256.Digest
        let endTick: Double
        let range: GpLoopBarRange?
        let rangeEnabled: Bool
        let wholeSongEnabled: Bool
        let plan: TempoStagePlan
        let stagesEnabled: Bool
        let progress: LoopStageProgress
        let rangeStartTempo: Double?
        let playbackSpeed: Double
        let legacyEnabled: Bool
        let legacyBaseSpeed: Double?
        let completedLoops: Int
        let lastStageTransport: TempoStageTransport
    }
    private struct PendingGpRecovery {
        // nil while reading the file, then bound to exactly one replacement load.
        let loadID: String?
        let snapshot: GpRecoverySnapshot
    }
    private var pendingGpRecovery: PendingGpRecovery?
    private var webContentRequiresReloadOnNextScore = false
    private var sceneActive = true

    init(settingsStore: FilePracticeSettingsStore = FilePracticeSettingsStore()) {
        self.settingsStore = settingsStore
        settingsStore.migrateGpPositions()
        interruptionRecovery.onBegan = { [weak self] in
            guard let self else { return nil }
            let standalone = self.isStandaloneMetronomePlaying
            guard self.interruptPlayback(reason: "session_interruption") else { return nil }
            return { [weak self] in
                guard let self, self.sceneActive, self.playerReady else { return }
                if standalone { self.startStandaloneMetronome() } else { self.requestGpPlayback() }
            }
        }
        interruptionRecovery.onDisconnect = { [weak self] in
            self?.handleAudioRouteChange(reason: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue)
        }
        NotificationCenter.default.publisher(for: AVAudioSession.mediaServicesWereResetNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.reportAudioOutputInfo(reason: "media_services_reset")
                self?.recoverWebContent()
            }
            .store(in: &audioObservers)
        NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] notification in
                let reason = (notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? NSNumber)?.uintValue
                self?.reportAudioOutputInfo(reason: "route_change", detail: reason)
            }
            .store(in: &audioObservers)
        NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] notification in
                let type = (notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue
                self?.reportAudioOutputInfo(reason: "interruption", detail: type)
            }
            .store(in: &audioObservers)
    }

    private func reportAudioOutputInfo(reason: String, detail: UInt? = nil) {
        let session = AVAudioSession.sharedInstance()
        let finite = { (value: Double) in value.isFinite && value >= 0 ? value : 0 }
        var info: [String: Any] = [
            "reason": reason,
            "prefersNoInterruptionsFromSystemAlerts": session.prefersNoInterruptionsFromSystemAlerts,
            "route": session.currentRoute.outputs.map { "\($0.portType.rawValue):\($0.portName)" }.joined(separator: ","),
            "sampleRate": finite(session.sampleRate),
            "outputLatency": finite(session.outputLatency),
            "ioBufferDuration": finite(session.ioBufferDuration)
        ]
        if let detail { info["detail"] = detail }
        ReproductionStore.shared.record("environment", "gp.audio_output", info.mapValues { String(describing: $0) })
        call("setAudioOutputInfo", arguments: [info], diagnosticOnly: true)
    }

    func handleAudioRouteChange(reason: UInt) {
        if reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
            interruptionRecovery.cancel()
            interruptPlayback(reason: "output_disconnected")
        }
    }

    @discardableResult private func interruptPlayback(reason: String) -> Bool {
        guard isPlaying || gpPlayRequestPending || isStandaloneMetronomePlaying else { return false }
        if isPlaying || gpPlayRequestPending { gpPausedForAudioInterruption = true }
        ReproductionStore.shared.record("incident", "gp.audio_interrupted", [
            "reason": reason,
            "alertProtectionBeforePause": String(AVAudioSession.sharedInstance().prefersNoInterruptionsFromSystemAlerts)
        ])
        pause()
        return true
    }

    func recoverWebContent() {
        pendingGpRecovery = nil
        gpPlayRequestID = nil
        gpPlayRequestPending = false
        cancelTransfers()
        scoreLoadID = nil
        loadPhase = nil
        interruptionRecovery.cancel()
        stopStandaloneMetronome()
        recoveryTask?.cancel()
        recoveryTask = nil
        updatePracticeClock(isPlaying: false)
        nativeBackingPlayer.reset()
        nativeBackingPlaybackRequested = false
        nativeBackingStarted = false
        isPlaying = false
        playerReady = false
        rendererReady = false
        didSendSoundFont = false
        webContentRequiresReloadOnNextScore = true
        guard recoveryAttempts < 1 else {
            errorMessage = "谱面进程再次中断，请重新打开文件。"
            return
        }
        recoveryAttempts += 1
        guard let currentFileName, webView != nil else { return }
        if didApplyPendingProfile, let score, let currentScoreDigest {
            // isPlaying was cleared above, so the copied stage clock is already frozen.
            pendingGpRecovery = PendingGpRecovery(loadID: nil, snapshot: GpRecoverySnapshot(
                fileName: currentFileName, metadata: score, scoreDigest: currentScoreDigest, endTick: position.endTick,
                range: loopRange, rangeEnabled: rangeLoopingEnabled, wholeSongEnabled: wholeSongLoopingEnabled,
                plan: gpStages, stagesEnabled: gpStagesEnabled, progress: gpProgress,
                rangeStartTempo: gpRangeStartTempo, playbackSpeed: playbackSpeed,
                legacyEnabled: speedLadderEnabled, legacyBaseSpeed: speedLadderBaseSpeed,
                completedLoops: completedLoops, lastStageTransport: lastStageTransport))
        }
        let url = RiffLoopDocumentStore().folderURL(for: .guitarPro).appendingPathComponent(currentFileName)
        recoveryTask = Task { [weak self] in
            do {
                let data = try await Task.detached(priority: .userInitiated) { try Data(contentsOf: url) }.value
                guard !Task.isCancelled, let self, self.currentFileName == currentFileName else { return }
                self.recoveryTask = nil
                let snapshot = self.pendingGpRecovery?.snapshot
                self.loadScore(data: data, fileName: currentFileName, recovering: snapshot)
                self.recoveryAttempts = 1
            } catch {
                guard !Task.isCancelled else { return }
                self?.recoveryTask = nil
                self?.pendingGpRecovery = nil
                self?.errorMessage = "谱面进程已中断，重新读取失败：\(error.localizedDescription)"
            }
        }
    }

    func attach(webView: WKWebView) {
        self.webView = webView
    }

    func loadScore(data: Data, fileName: String) {
        loadScore(data: data, fileName: fileName, recovering: nil)
    }

    private func loadScore(data: Data, fileName: String, recovering snapshot: GpRecoverySnapshot?) {
        pendingGpRecovery = nil
        gpPausedForAudioInterruption = false
        currentScoreDigest = SHA256.hash(data: data)
        gpPlayRequestID = nil
        gpPlayRequestPending = false
        cancelTransfers()
        pendingScoreData = nil
        loadPhase = .waitingForRenderer
        renderMetrics = nil
        scoreLoadID = UUID().uuidString
        if let snapshot, snapshot.fileName == fileName {
            pendingGpRecovery = PendingGpRecovery(loadID: scoreLoadID, snapshot: snapshot)
        }
        interruptionRecovery.cancel()
        stopStandaloneMetronome()
        recoveryTask?.cancel()
        recoveryTask = nil
        recoveryAttempts = 0
        if let previous = reproductionLoad { ReproductionRecorder.shared.end(previous, result: "superseded_by_file_switch") }
        reproductionLoad = ReproductionRecorder.shared.begin("gp.load_until_player_ready", details: ["file": fileName])
        ReproductionStore.shared.update(["gp.loadID": reproductionLoad ?? ""])
        let input = RiffLoopDocumentStore().folderURL(for: .guitarPro).appendingPathComponent(fileName)
        ReproductionStore.shared.capture(input, role: "gp", loadedData: data)
        reproductionSnapshot()
        let reproductionOperation = ReproductionRecorder.shared.begin("gp.loadScore", details: ["data": String(describing: data.count), "fileName": String(describing: fileName)])
        defer {
            reproductionSnapshot()
            ReproductionRecorder.shared.end(reproductionOperation, result: "method_returned; check subsequent state/async events")
        }
        if rendererReady { pause() }
        updatePracticeClock(isPlaying: false)
        saveProfile()
        isPlaying = false
        loopSelection = GpLoopSelectionStateMachine()
        nativeBackingPlayer.reset()
        nativeBackingPlaybackRequested = false
        nativeBackingStarted = false
        nativeBackingSyncPoints = []
        speedLadderBaseSpeed = nil
        gpStagesEnabled = false
        gpRangeStartTempo = nil
        gpProgress = LoopStageProgress()
        lastStageTransport = .gp
        standaloneStagesEnabled = false
        standaloneStageOffset = 0
        gapFirstMeasure = 0
        standaloneSchedule = nil
        standalonePreparedStage = nil
        currentFileName = fileName
        resumeAwaitingPosition = nil
        pendingProfile = (try? settingsStore.load(
            GpPracticeProfile.self,
            kind: .guitarPro,
            fileName: fileName
        )) ?? GpPracticeProfile()
        pendingResumeTick = pendingProfile.lastPositionTick.isFinite
            && pendingProfile.lastPositionTick > 0
            ? pendingProfile.lastPositionTick
            : nil
        lastProfileSaveDate = Date()
        metronomeSubdivisionFactor = [1, 2, 4, 8].contains(pendingProfile.metronomeSubdivisionFactor)
            ? pendingProfile.metronomeSubdivisionFactor
            : 1
        beatAccents = pendingProfile.beatAccents.isEmpty
            ? defaultGpBeatAccents(beatsPerMeasure: 4)
            : pendingProfile.beatAccents
        didApplyPendingProfile = false
        score = nil
        playerReady = false
        position = GpPlaybackPosition(currentTime: 0, totalTime: 0, currentTick: 0, endTick: 0)
        baseBpm = 120
        completedLoops = 0
        sessionPracticeMilliseconds = 0
        selectedBar = nil
        loopRange = nil
        loopPreview = nil
        loopSelectionMessage = nil
        errorMessage = nil
        backingDiagnosticLines = []
        backingProbeDiagnostic = nil

        if webContentRequiresReloadOnNextScore, let webView {
            pendingScoreData = data
            webView.reload()
            return
        }
        guard rendererReady else {
            pendingScoreData = data
            return
        }
        sendScore(data)
    }

    func togglePlayback() {
        interruptionRecovery.cancel()
        stopStandaloneMetronome()
        reproductionSnapshot()
        let reproductionOperation = ReproductionRecorder.shared.begin("gp.togglePlayback", details: [:])
        defer {
            reproductionSnapshot()
            ReproductionRecorder.shared.end(reproductionOperation, result: "method_returned; check subsequent state/async events")
        }
        guard playerReady, !loopSelection.isDragging else { return }
        if isPlaying || gpPlayRequestPending {
            // Silence native accompaniment at the tap, without waiting for WebKit.
            pause()
        } else {
            requestGpPlayback()
        }
    }

    private func requestGpPlayback() {
        guard playerReady, !loopSelection.isDragging else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            systemAlertPreference.begin()
            try session.setActive(true)
            reportAudioOutputInfo(reason: "playback_activated")
            call("setOutputLatency", arguments: [session.outputLatency + session.ioBufferDuration])
        } catch {
            systemAlertPreference.end()
            errorMessage = "音频输出暂不可用：\(error.localizedDescription)"
            return
        }
        gpPausedForAudioInterruption = false
        let requestID = UUID().uuidString
        gpPlayRequestID = requestID
        gpPlayRequestPending = true
        call("play", arguments: [requestID])
    }

    func toggleStandaloneMetronome() {
        interruptionRecovery.cancel()
        if isStandaloneMetronomePlaying { stopStandaloneMetronome(); return }
        guard playerReady else { return }
        pause()
        startStandaloneMetronome()
    }

    private var standaloneElapsed: Double {
        guard let anchor = standaloneStageAnchor else { return standaloneStageOffset }
        return max(standaloneStageOffset, anchor.mediaTime(forHostTime: CACurrentMediaTime()))
    }

    var playingStandaloneBpm: Int {
        standaloneStagesEnabled ? stageReadout(for: .standalone).bpm : Int(standaloneBpm)
    }

    func setStandaloneStages(_ plan: TempoStagePlan) {
        guard plan.valid(in: 30...300, timedOnly: true), plan != standaloneStages else { return }
        if standaloneStagesEnabled { stopStandaloneMetronome() }
        standaloneSchedule = nil
        standalonePreparedStage = nil
        standaloneStageOffset = 0
        gapFirstMeasure = 0
        standaloneStages = plan
        hasStandalonePlan = true
        saveProfile()
    }

    func setStandaloneStagesEnabled(_ enabled: Bool) {
        guard standaloneStagesEnabled != enabled else { return }
        stopStandaloneMetronome()
        standaloneStageOffset = 0
        gapFirstMeasure = 0
        standaloneSchedule = nil
        standalonePreparedStage = nil
        standaloneStagesEnabled = enabled
        if enabled { hasStandalonePlan = true; lastStageTransport = .standalone }
        saveProfile()
    }

    func setStandaloneGap(_ pattern: MetronomeGapPattern) {
        guard pattern.valid, pattern != standaloneGap else { return }
        standaloneGap = pattern
        if isStandaloneMetronomePlaying {
            gapFirstMeasure = standaloneMetronome.setGapOnNextMeasure(pattern)
        } else if pattern.enabled {
            let eventsPerBar = Int64(standaloneBeatsPerMeasure * standaloneSubdivisionFactor)
            let next = standaloneSchedule?.position(at: standaloneElapsed).nextEvent
                ?? Int64(ceil(standaloneElapsed * standaloneBpm * Double(standaloneSubdivisionFactor) / 60 - 1e-9))
            gapFirstMeasure = (next + eventsPerBar - 1) / eventsPerBar
        }
        saveProfile()
    }

    private func startStandaloneMetronome() {
        do {
            let subdivision: Subdivision = switch standaloneSubdivisionFactor {
            case 2: .eighth
            case 4: .sixteenth
            case 8: .thirtySecond
            default: .quarter
            }
            let accents = (0..<standaloneBeatsPerMeasure).map { index in
                index < standaloneBeatAccents.count ? BeatAccent(rawValue: standaloneBeatAccents[index].rawValue) ?? .normal
                    : (index == 0 ? .strong : .normal)
            }
            let schedule = standaloneStagesEnabled ? MetronomeStageSchedule(plan: standaloneStages,
                beats: standaloneBeatsPerMeasure, subdivisions: standaloneSubdivisionFactor) : nil
            let selectedStart = standalonePreparedStage.flatMap { schedule?.start(of: $0) }
            let offset = selectedStart?.start ?? (schedule != nil || standaloneGap.enabled ? standaloneElapsed : 0)
            let firstGapMeasure = selectedStart.map {
                $0.firstEvent / Int64(standaloneBeatsPerMeasure * standaloneSubdivisionFactor)
            } ?? gapFirstMeasure
            let anchor = TransportAnchor(mediaTime: offset, hostTime: CACurrentMediaTime() + 0.1, mediaRate: 1)
            try standaloneMetronome.synchronize(
                timeline: BeatTimeline(bpm: standaloneBpm, beatOffset: 0, subdivision: subdivision,
                    quarterNotesPerMeasure: standaloneBeatsPerMeasure, beatAccents: accents),
                anchor: anchor, volume: Float(standaloneVolume), stageSchedule: schedule, gap: standaloneGap, gapFirstMeasure: firstGapMeasure)
            standaloneSchedule = schedule
            standaloneStageOffset = offset
            standaloneStageAnchor = anchor
            standalonePreparedStage = nil
            gapFirstMeasure = firstGapMeasure
            lastStageTransport = .standalone
            isStandaloneMetronomePlaying = true
            updatePracticeClock(isPlaying: true)
        } catch {
            standaloneStageOffset = standaloneElapsed
            standaloneStageAnchor = nil
            standaloneMetronome.stop()
            updatePracticeClock(isPlaying: false)
            isStandaloneMetronomePlaying = false
            errorMessage = "独立节拍器启动失败：\(error.localizedDescription)"
        }
    }

    private func stopStandaloneMetronome() {
        guard isStandaloneMetronomePlaying else { return }
        standaloneStageOffset = standaloneElapsed
        standaloneStageAnchor = nil
        standaloneMetronome.stop()
        isStandaloneMetronomePlaying = false
        updatePracticeClock(isPlaying: false)
    }

    func setStandaloneBpm(_ value: Double) {
        guard value.isFinite else { return }
        standaloneBpm = min(300, max(30, value.rounded()))
        if !hasStandalonePlan { standaloneStages = .initial(bpm: Int(standaloneBpm), unit: .seconds) }
        if isStandaloneMetronomePlaying { startStandaloneMetronome() }
        saveProfile()
    }

    func setStandaloneBeats(_ value: Int) {
        standaloneBeatsPerMeasure = min(16, max(1, value))
        standaloneBeatAccents = (0..<standaloneBeatsPerMeasure).map { index in
            standaloneBeatAccents.indices.contains(index) ? standaloneBeatAccents[index] : (index == 0 ? .strong : .normal)
        }
        if isStandaloneMetronomePlaying { startStandaloneMetronome() }
        saveProfile()
    }

    func setStandaloneVolume(_ value: Double) {
        guard value.isFinite else { return }
        standaloneVolume = PracticeAudioVolume.clamp(value)
        if isStandaloneMetronomePlaying { startStandaloneMetronome() }
        saveProfile()
    }

    func setStandaloneSubdivision(_ factor: Int) {
        guard [1, 2, 4, 8].contains(factor) else { return }
        standaloneSubdivisionFactor = factor
        if isStandaloneMetronomePlaying { startStandaloneMetronome() }
        saveProfile()
    }

    func cycleStandaloneAccent(at index: Int) {
        guard standaloneBeatAccents.indices.contains(index) else { return }
        standaloneBeatAccents[index] = standaloneBeatAccents[index].next
        if isStandaloneMetronomePlaying { startStandaloneMetronome() }
        saveProfile()
    }

    func leaveMode() {
        pendingGpRecovery = nil
        cancelTransfers()
        loadPhase = nil
        scoreLoadID = nil
        recoveryTask?.cancel()
        recoveryTask = nil
        pendingScoreData = nil
        if let operation = reproductionLoad {
            ReproductionRecorder.shared.end(operation, result: "cancelled: left_gp_mode")
            reproductionLoad = nil
        }
        pause()
        clearLoop()
        setWholeSongLoopingEnabled(false)
    }

    func pause() {
        gpPlayRequestID = nil
        gpPlayRequestPending = false
        interruptionRecovery.cancel()
        stopStandaloneMetronome()
        reproductionSnapshot()
        let reproductionOperation = ReproductionRecorder.shared.begin("gp.pause", details: [:])
        defer {
            reproductionSnapshot()
            ReproductionRecorder.shared.end(reproductionOperation, result: "method_returned; check subsequent state/async events")
        }
        nativeBackingPlayer.pause()
        nativeBackingPlaybackRequested = false
        nativeBackingStarted = false
        isPlaying = false
        updatePracticeClock(isPlaying: false)
        call("pause")
    }

    func stop() {
        gpPlayRequestID = nil
        gpPlayRequestPending = false
        resumeAwaitingPosition = nil
        interruptionRecovery.cancel()
        stopStandaloneMetronome()
        reproductionSnapshot()
        let reproductionOperation = ReproductionRecorder.shared.begin("gp.stop", details: [:])
        defer {
            reproductionSnapshot()
            ReproductionRecorder.shared.end(reproductionOperation, result: "method_returned; check subsequent state/async events")
        }
        nativeBackingPlayer.pause()
        nativeBackingPlaybackRequested = false
        nativeBackingStarted = false
        isPlaying = false
        updatePracticeClock(isPlaying: false)
        if gpStagesEnabled { gpProgress = LoopStageProgress(); applyEffectivePlaybackSpeed() }
        call("stop")
    }

    func seek(to tick: Double, userInitiated: Bool = false) {
        resumeAwaitingPosition = nil
        if userInitiated { interruptionRecovery.cancel() }
        reproductionSnapshot()
        let reproductionOperation = ReproductionRecorder.shared.begin("gp.seek", details: ["tick": String(describing: tick)])
        defer {
            reproductionSnapshot()
            ReproductionRecorder.shared.end(reproductionOperation, result: "method_returned; check subsequent state/async events")
        }
        call("seekTick", arguments: [tick, userInitiated])
    }

    private func updateSuggestedGpStages() {
        guard !hasGpPlan, !gpStagesEnabled else { return }
        gpStages = .initial(bpm: Int(practiceStartBpm.rounded()), unit: .loops, range: stageBpmRange)
    }

    func setPlaybackSpeed(_ speed: Double) {
        guard !isRecoveringPractice else { return }
        reproductionSnapshot()
        let reproductionOperation = ReproductionRecorder.shared.begin("gp.setPlaybackSpeed", details: ["speed": String(describing: speed)])
        defer {
            reproductionSnapshot()
            ReproductionRecorder.shared.end(reproductionOperation, result: "method_returned; check subsequent state/async events")
        }
        guard speed.isFinite else { return }
        playbackSpeed = min(max(speed, practiceSpeedRange.lowerBound), practiceSpeedRange.upperBound)
        if speedLadderEnabled {
            speedLadderBaseSpeed = playbackSpeed
        }
        speedLadderTarget = max(speedLadderTarget, playbackSpeed)
        completedLoops = 0
        highestPracticeSpeed = max(highestPracticeSpeed, playbackSpeed)
        updateSuggestedGpStages()
        applyEffectivePlaybackSpeed()
        saveProfile()
    }

    func setScoreZoom(_ value: Double) {
        reproductionSnapshot()
        let reproductionOperation = ReproductionRecorder.shared.begin("gp.setScoreZoom", details: ["value": String(describing: value)])
        defer {
            reproductionSnapshot()
            ReproductionRecorder.shared.end(reproductionOperation, result: "method_returned; check subsequent state/async events")
        }
        scoreZoom = value.isFinite ? min(max((value * 10).rounded() / 10, 0.8), 1.5) : 1
        call("setScoreZoom", arguments: [scoreZoom])
        saveProfile()
    }

    func setBaseBpm(_ bpm: Double) {
        guard !isRecoveringPractice else { return }
        reproductionSnapshot()
        let reproductionOperation = ReproductionRecorder.shared.begin("gp.setBaseBpm", details: ["bpm": String(describing: bpm)])
        defer {
            reproductionSnapshot()
            ReproductionRecorder.shared.end(reproductionOperation, result: "method_returned; check subsequent state/async events")
        }
        guard bpm.isFinite else { return }
        baseBpm = min(max(bpm.rounded(), customBpmRange.lowerBound), customBpmRange.upperBound)
        playbackSpeed = min(max(playbackSpeed, practiceSpeedRange.lowerBound), practiceSpeedRange.upperBound)
        if let speedLadderBaseSpeed {
            self.speedLadderBaseSpeed = min(max(speedLadderBaseSpeed, practiceSpeedRange.lowerBound), practiceSpeedRange.upperBound)
        }
        speedLadderTarget = min(max(speedLadderTarget, playbackSpeed), practiceSpeedRange.upperBound)
        completedLoops = 0
        updateSuggestedGpStages()
        applyEffectivePlaybackSpeed()
        saveProfile()
    }

    func resetBaseBpm() {
        guard !isRecoveringPractice else { return }
        reproductionSnapshot()
        let reproductionOperation = ReproductionRecorder.shared.begin("gp.resetBaseBpm", details: [:])
        defer {
            reproductionSnapshot()
            ReproductionRecorder.shared.end(reproductionOperation, result: "method_returned; check subsequent state/async events")
        }
        baseBpm = originalBaseBpm
        completedLoops = 0
        updateSuggestedGpStages()
        applyEffectivePlaybackSpeed()
        saveProfile()
    }

    func showTracks(_ indices: [Int]) {
        reproductionSnapshot()
        let reproductionOperation = ReproductionRecorder.shared.begin("gp.showTracks", details: ["indices": String(describing: indices)])
        defer {
            reproductionSnapshot()
            ReproductionRecorder.shared.end(reproductionOperation, result: "method_returned; check subsequent state/async events")
        }
        if let first = indices.first { displayedTrack = first }
        call("showTracks", arguments: [indices])
        saveProfile()
    }

    func setTrackMute(index: Int, muted: Bool) {
        reproductionSnapshot()
        let reproductionOperation = ReproductionRecorder.shared.begin("gp.setTrackMute", details: ["index": String(describing: index), "muted": String(describing: muted)])
        defer {
            reproductionSnapshot()
            ReproductionRecorder.shared.end(reproductionOperation, result: "method_returned; check subsequent state/async events")
        }
        if muted { mutedTracks.insert(index) } else { mutedTracks.remove(index) }
        call("setTrackMute", arguments: [index, muted])
        saveProfile()
    }

    func setTrackSolo(index: Int, solo: Bool) {
        reproductionSnapshot()
        let reproductionOperation = ReproductionRecorder.shared.begin("gp.setTrackSolo", details: ["index": String(describing: index), "solo": String(describing: solo)])
        defer {
            reproductionSnapshot()
            ReproductionRecorder.shared.end(reproductionOperation, result: "method_returned; check subsequent state/async events")
        }
        if solo {
            if let previous = soloTrack, previous != index {
                call("setTrackSolo", arguments: [previous, false])
            }
            soloTrack = index
        } else if soloTrack == index {
            soloTrack = nil
        }
        call("setTrackSolo", arguments: [index, solo])
        saveProfile()
    }

    func setTrackVolume(index: Int, volume: Double) {
        reproductionSnapshot()
        let reproductionOperation = ReproductionRecorder.shared.begin("gp.setTrackVolume", details: ["index": String(describing: index), "volume": String(describing: volume)])
        defer {
            reproductionSnapshot()
            ReproductionRecorder.shared.end(reproductionOperation, result: "method_returned; check subsequent state/async events")
        }
        trackVolumes[index] = PracticeAudioVolume.clamp(volume)
        call("setTrackVolume", arguments: [index, trackVolumes[index] ?? 1])
        saveProfile()
    }

    func setTrackTimbre(index: Int, program: Int) {
        guard playerReady,
              score?.tracks.first(where: { $0.index == index })?.canChangeTimbre == true,
              program == -1 || GpTrackTimbre(rawValue: program) != nil,
              (trackTimbres[index] ?? -1) != program else { return }
        pause()
        if program == -1 {
            trackTimbres.removeValue(forKey: index)
        } else {
            trackTimbres[index] = program
        }
        playerReady = false
        call("setTrackTimbre", arguments: [index, program])
        saveProfile()
    }

    func setMasterVolume(_ volume: Double) {
        reproductionSnapshot()
        let reproductionOperation = ReproductionRecorder.shared.begin("gp.setMasterVolume", details: ["volume": String(describing: volume)])
        defer {
            reproductionSnapshot()
            ReproductionRecorder.shared.end(reproductionOperation, result: "method_returned; check subsequent state/async events")
        }
        masterVolume = PracticeAudioVolume.clamp(volume)
        call("setMasterVolume", arguments: [masterVolume])
        saveProfile()
    }

    func setBackingVolume(_ volume: Double) {
        reproductionSnapshot()
        let reproductionOperation = ReproductionRecorder.shared.begin("gp.setBackingVolume", details: ["volume": String(describing: volume)])
        defer {
            reproductionSnapshot()
            ReproductionRecorder.shared.end(reproductionOperation, result: "method_returned; check subsequent state/async events")
        }
        backingVolume = PracticeAudioVolume.clamp(volume)
        nativeBackingPlayer.setVolume(backingVolume)
        call("setBackingVolume", arguments: [backingVolume])
        saveProfile()
    }

    func setSynthEnabled(_ enabled: Bool) {
        reproductionSnapshot()
        let reproductionOperation = ReproductionRecorder.shared.begin("gp.setSynthEnabled", details: ["enabled": String(describing: enabled)])
        defer {
            reproductionSnapshot()
            ReproductionRecorder.shared.end(reproductionOperation, result: "method_returned; check subsequent state/async events")
        }
        synthEnabled = enabled
        call("setSynthEnabled", arguments: [enabled])
        saveProfile()
    }

    func setBackingEnabled(_ enabled: Bool) {
        reproductionSnapshot()
        let reproductionOperation = ReproductionRecorder.shared.begin("gp.setBackingEnabled", details: ["enabled": String(describing: enabled)])
        defer {
            reproductionSnapshot()
            ReproductionRecorder.shared.end(reproductionOperation, result: "method_returned; check subsequent state/async events")
        }
        backingEnabled = enabled
        if !enabled {
            nativeBackingPlayer.pause()
            nativeBackingPlaybackRequested = false
            nativeBackingStarted = false
        }
        call("setBackingEnabled", arguments: [enabled])
        saveProfile()
    }

    func setMetronomeVolume(_ volume: Double) {
        reproductionSnapshot()
        let reproductionOperation = ReproductionRecorder.shared.begin("gp.setMetronomeVolume", details: ["volume": String(describing: volume)])
        defer {
            reproductionSnapshot()
            ReproductionRecorder.shared.end(reproductionOperation, result: "method_returned; check subsequent state/async events")
        }
        metronomeVolume = PracticeAudioVolume.clamp(volume)
        call("setMetronomeVolume", arguments: [metronomeEnabled ? metronomeVolume : 0])
        call("setCountInVolume", arguments: [effectiveCountInVolume])
        saveProfile()
    }

    func setMetronomeEnabled(_ enabled: Bool) {
        reproductionSnapshot()
        let reproductionOperation = ReproductionRecorder.shared.begin("gp.setMetronomeEnabled", details: ["enabled": String(describing: enabled)])
        defer {
            reproductionSnapshot()
            ReproductionRecorder.shared.end(reproductionOperation, result: "method_returned; check subsequent state/async events")
        }
        metronomeEnabled = enabled
        if enabled, metronomeVolume == 0 { metronomeVolume = 0.85 }
        call("setMetronomeVolume", arguments: [enabled ? metronomeVolume : 0])
        call("setCountInVolume", arguments: [effectiveCountInVolume])
        saveProfile()
    }

    func cycleCountInAccent(at index: Int) {
        guard countInAccents.indices.contains(index) else { return }
        countInAccents[index] = countInAccents[index].next
        call("setCountInAccents", arguments: [countInAccents.map(\.rawValue)])
        saveProfile()
        ReproductionStore.shared.record("action", "gp.count_in_accent", ["beat": String(index), "accent": countInAccents[index].rawValue])
    }

    func setCountInEnabled(_ enabled: Bool) {
        reproductionSnapshot()
        let reproductionOperation = ReproductionRecorder.shared.begin("gp.setCountInEnabled", details: ["enabled": String(describing: enabled)])
        defer {
            reproductionSnapshot()
            ReproductionRecorder.shared.end(reproductionOperation, result: "method_returned; check subsequent state/async events")
        }
        countInEnabled = enabled
        if enabled, metronomeVolume == 0 { setMetronomeVolume(0.85) }
        call("setCountInAccents", arguments: [countInAccents.map(\.rawValue)])
        call("setCountInVolume", arguments: [effectiveCountInVolume])
        saveProfile()
    }

    func setMetronomeSubdivisionFactor(_ factor: Int) {
        reproductionSnapshot()
        let reproductionOperation = ReproductionRecorder.shared.begin("gp.setMetronomeSubdivisionFactor", details: ["factor": String(describing: factor)])
        defer {
            reproductionSnapshot()
            ReproductionRecorder.shared.end(reproductionOperation, result: "method_returned; check subsequent state/async events")
        }
        guard [1, 2, 4, 8].contains(factor), factor != metronomeSubdivisionFactor else { return }
        metronomeSubdivisionFactor = factor
        playerReady = false
        call("setMetronomeSubdivision", arguments: [factor])
        saveProfile()
    }

    func cycleBeatAccent(at index: Int) {
        reproductionSnapshot()
        let reproductionOperation = ReproductionRecorder.shared.begin("gp.cycleBeatAccent", details: ["index": String(describing: index)])
        defer {
            reproductionSnapshot()
            ReproductionRecorder.shared.end(reproductionOperation, result: "method_returned; check subsequent state/async events")
        }
        guard beatAccents.indices.contains(index) else { return }
        beatAccents[index] = beatAccents[index].next
        call("setBeatAccents", arguments: [beatAccents.map(\.rawValue), true])
        saveProfile()
    }

    func setRangeLoopingEnabled(_ enabled: Bool) {
        if pendingGpRecovery?.snapshot.rangeEnabled != enabled { pendingGpRecovery = nil }
        reproductionSnapshot()
        let reproductionOperation = ReproductionRecorder.shared.begin("gp.setRangeLoopingEnabled", details: ["enabled": String(describing: enabled)])
        defer {
            reproductionSnapshot()
            ReproductionRecorder.shared.end(reproductionOperation, result: "method_returned; check subsequent state/async events")
        }
        guard loopRange != nil else { return }
        if !enabled {
            handle(loopSelection.dragCancel())
            restoreSpeedBeforeLadder(reason: "range_loop_disabled")
        }
        rangeLoopingEnabled = enabled
        if enabled { wholeSongLoopingEnabled = false }
        completedLoops = 0
        call("setRangeLoopingEnabled", arguments: [enabled])
        call("setCountInAccents", arguments: [countInAccents.map(\.rawValue)])
        call("setCountInVolume", arguments: [effectiveCountInVolume])
        saveProfile()
    }

    func setWholeSongLoopingEnabled(_ enabled: Bool) {
        if pendingGpRecovery?.snapshot.wholeSongEnabled != enabled { pendingGpRecovery = nil }
        reproductionSnapshot()
        let reproductionOperation = ReproductionRecorder.shared.begin("gp.setWholeSongLoopingEnabled", details: ["enabled": String(describing: enabled)])
        defer {
            reproductionSnapshot()
            ReproductionRecorder.shared.end(reproductionOperation, result: "method_returned; check subsequent state/async events")
        }
        if enabled {
            handle(loopSelection.dragCancel())
            restoreSpeedBeforeLadder(reason: "whole_song_enabled")
        }
        wholeSongLoopingEnabled = enabled
        if enabled { rangeLoopingEnabled = false }
        completedLoops = 0
        call("setWholeSongLoopingEnabled", arguments: [enabled])
        call("setCountInAccents", arguments: [countInAccents.map(\.rawValue)])
        call("setCountInVolume", arguments: [effectiveCountInVolume])
        saveProfile()
    }

    func setLoopCountInEnabled(_ enabled: Bool) {
        reproductionSnapshot()
        let reproductionOperation = ReproductionRecorder.shared.begin("gp.setLoopCountInEnabled", details: ["enabled": String(describing: enabled)])
        defer {
            reproductionSnapshot()
            ReproductionRecorder.shared.end(reproductionOperation, result: "method_returned; check subsequent state/async events")
        }
        loopCountInEnabled = enabled
        if enabled, metronomeVolume == 0 { setMetronomeVolume(0.85) }
        call("setLoopCountInEnabled", arguments: [enabled])
        call("setCountInAccents", arguments: [countInAccents.map(\.rawValue)])
        call("setCountInVolume", arguments: [effectiveCountInVolume])
        saveProfile()
    }

    func setSpeedLadderEnabled(_ enabled: Bool) {
        if pendingGpRecovery?.snapshot.legacyEnabled != enabled { pendingGpRecovery = nil }
        reproductionSnapshot()
        let reproductionOperation = ReproductionRecorder.shared.begin("gp.setSpeedLadderEnabled", details: ["enabled": String(describing: enabled)])
        defer {
            reproductionSnapshot()
            ReproductionRecorder.shared.end(reproductionOperation, result: "method_returned; check subsequent state/async events")
        }
        guard speedLadderEnabled != enabled else { return }
        if enabled {
            if gpStagesEnabled { setGpStagesEnabled(false) }
            speedLadderBaseSpeed = playbackSpeed
            speedLadderTarget = max(speedLadderTarget, playbackSpeed)
            speedLadderEnabled = true
        } else {
            restoreSpeedBeforeLadder(reason: "legacy_ladder_disabled")
        }
        completedLoops = 0
        saveProfile()
    }

    func setSpeedLadderTarget(_ target: Double) {
        guard !isRecoveringPractice else { return }
        reproductionSnapshot()
        let reproductionOperation = ReproductionRecorder.shared.begin("gp.setSpeedLadderTarget", details: ["target": String(describing: target)])
        defer {
            reproductionSnapshot()
            ReproductionRecorder.shared.end(reproductionOperation, result: "method_returned; check subsequent state/async events")
        }
        speedLadderTarget = min(max(target, playbackSpeed), practiceSpeedRange.upperBound)
        completedLoops = 0
        saveProfile()
    }

    func setLoopsPerSpeedStep(_ loops: Int) {
        guard !isRecoveringPractice else { return }
        reproductionSnapshot()
        let reproductionOperation = ReproductionRecorder.shared.begin("gp.setLoopsPerSpeedStep", details: ["loops": String(describing: loops)])
        defer {
            reproductionSnapshot()
            ReproductionRecorder.shared.end(reproductionOperation, result: "method_returned; check subsequent state/async events")
        }
        loopsPerSpeedStep = min(max(loops, 1), 10)
        completedLoops = 0
        saveProfile()
    }

    func setSpeedLadderStep(_ step: Double) {
        guard !isRecoveringPractice else { return }
        reproductionSnapshot()
        let reproductionOperation = ReproductionRecorder.shared.begin("gp.setSpeedLadderStep", details: ["step": String(describing: step)])
        defer {
            reproductionSnapshot()
            ReproductionRecorder.shared.end(reproductionOperation, result: "method_returned; check subsequent state/async events")
        }
        speedLadderStep = min(max(step, 0.01), 0.25)
        completedLoops = 0
        saveProfile()
    }

    func clearLoop() {
        pendingGpRecovery = nil
        reproductionSnapshot()
        let reproductionOperation = ReproductionRecorder.shared.begin("gp.clearLoop", details: [:])
        defer {
            reproductionSnapshot()
            ReproductionRecorder.shared.end(reproductionOperation, result: "method_returned; check subsequent state/async events")
        }
        restoreSpeedBeforeLadder(reason: "loop_cleared")
        loopSelection = GpLoopSelectionStateMachine()
        gpRangeStartTempo = nil
        loopRange = nil
        loopPreview = nil
        loopSelectionMessage = nil
        rangeLoopingEnabled = false
        completedLoops = 0
        call("clearPlaybackRange")
        call("setCountInAccents", arguments: [countInAccents.map(\.rawValue)])
        call("setCountInVolume", arguments: [effectiveCountInVolume])
        saveProfile()
    }

    func setSceneActive(_ isActive: Bool) {
        if !isActive { interruptionRecovery.cancel(); stopStandaloneMetronome() }
        reproductionSnapshot()
        let reproductionOperation = ReproductionRecorder.shared.begin("gp.setSceneActive", details: ["isActive": String(describing: isActive)])
        defer {
            reproductionSnapshot()
            ReproductionRecorder.shared.end(reproductionOperation, result: "method_returned; check subsequent state/async events")
        }
        if !isActive {
            gpPlayRequestID = nil
            gpPlayRequestPending = false
            nativeBackingPlayer.pause()
            nativeBackingPlaybackRequested = false
            nativeBackingStarted = false
            isPlaying = false
            updatePracticeClock(isPlaying: false)
            saveProfile()
        }
        sceneActive = isActive
        reportAudioOutputInfo(reason: isActive ? "scene_active" : "scene_inactive")
        guard rendererReady else { return }
        call("lifecycle", arguments: [isActive])
    }

    func dismissError() {
        reproductionSnapshot()
        let reproductionOperation = ReproductionRecorder.shared.begin("gp.dismissError", details: [:])
        defer {
            reproductionSnapshot()
            ReproductionRecorder.shared.end(reproductionOperation, result: "method_returned; check subsequent state/async events")
        }
        errorMessage = nil
    }

    func reportImportError(_ error: Error) {
        reproductionSnapshot()
        let reproductionOperation = ReproductionRecorder.shared.begin("gp.reportImportError", details: ["error": String(describing: error)])
        defer {
            reproductionSnapshot()
            ReproductionRecorder.shared.end(reproductionOperation, result: "method_returned; check subsequent state/async events")
        }
        errorMessage = "GP 导入失败：\(error.localizedDescription)"
    }

    func receiveWebMessage(_ body: Any) {
        let envelope = body as? [String: Any]
        let messageID = envelope?["scoreLoadID"] as? String
        if let messageID, messageID != scoreLoadID { return }
        if let name = envelope?["event"] as? String,
           name == "playerStateChanged" || name == "playerFinished" || name == "rangeLoopCompleted",
           (envelope?["playRequestID"] as? String) != gpPlayRequestID { return }
        if let name = envelope?["event"] as? String, ["scoreLoaded", "backingAudioLoaded", "backingStream"].contains(name) {
            // Reject superseded scores before decoding potentially huge embedded audio.
            guard let messageID, messageID == scoreLoadID else { return }
        }
        do {
            receiveFromWeb(try GpBridgeEvent.decode(messageBody: body), scoreLoadID: messageID)
        } catch {
            receiveBridgeFailure(error)
        }
    }

    func receiveFromWeb(_ event: GpBridgeEvent, scoreLoadID messageID: String?) {
        if let messageID, messageID != scoreLoadID { return }
        switch event {
        case .scoreLoaded, .backingAudioLoaded, .backingStream:
            // These are emitted synchronously while parsing the particular score.
            // A delayed bridge message must not restore a previous file's audio.
            guard let messageID, messageID == scoreLoadID else { return }
        default:
            break
        }
        receive(event)
    }

    func receive(_ event: GpBridgeEvent) {
        switch event {
        case .ready:
            webContentRequiresReloadOnNextScore = false
            rendererReady = true
            reportAudioOutputInfo(reason: "renderer_ready")
            call("lifecycle", arguments: [sceneActive])
            guard sendBundledSoundFont() else { loadPhase = nil; return }
            if let pendingScoreData {
                self.pendingScoreData = nil
                sendScore(pendingScoreData)
            }
        case let .scoreLoaded(metadata):
            if !didApplyPendingProfile, let currentFileName { settingsStore.activateGpFile(currentFileName) }
            score = metadata
            refreshLoadPhase()
            if didApplyPendingProfile {
                applyCurrentSettings(to: metadata)
            } else {
                didApplyPendingProfile = true
                applyPendingProfile(to: metadata)
            }
        case let .renderFinished(metrics):
            renderMetrics = metrics
            refreshLoadPhase()
        case .playerReady:
            if backingTransfer != nil { playerReadyAfterBacking = true; return }
            if let operation = reproductionLoad { ReproductionRecorder.shared.end(operation, result: "player_ready_observed; correlate bridge generation") }
            reproductionLoad = nil
            playerReady = true
            refreshLoadPhase()
            // MIDI/player replacement can reset settings after scoreLoaded.
            applyPlayerSettings()
            if let pendingResumeTick {
                self.pendingResumeTick = nil
                let target = gpResumeTick(savedTick: pendingResumeTick, loopRange: loopRange,
                                          rangeLoopingEnabled: rangeLoopingEnabled)
                seek(to: target)
                resumeAwaitingPosition = target
            }
        case let .timbreReloadStarted(reload):
            if reload.tick.isFinite { pendingResumeTick = max(0, reload.tick) }
        case let .positionChanged(position):
            if let target = resumeAwaitingPosition {
                let expected = position.endTick > 0 ? min(target, position.endTick) : target
                if abs(position.currentTick - expected) <= 2 || (isPlaying && position.currentTick > 0) {
                    resumeAwaitingPosition = nil
                }
            }
            if let range = loopRange, abs(position.currentTick - range.startTick) <= 1,
               let tempo = position.originalTempo, tempo.isFinite, tempo > 0, gpRangeStartTempo != tempo {
                gpRangeStartTempo = tempo
                if gpStagesEnabled { applyEffectivePlaybackSpeed() }
            }
            if position.isSeek != true && isPlaying { recoveryAttempts = 0 }
            self.position = position
            synchronizeNativeBacking(to: position)
            if
                pendingResumeTick == nil, resumeAwaitingPosition == nil,
                playerReady,
                didApplyPendingProfile, let currentFileName,
                Date().timeIntervalSince(lastProfileSaveDate) >= 2
            {
                settingsStore.saveGpPosition(position.currentTick, fileName: currentFileName)
                lastProfileSaveDate = Date()
            }
        case let .playerStateChanged(state):
            // Reset/seek can publish Paused during play() itself. Its Boolean result reports rejection.
            if gpPlayRequestPending && state.state != 1 && state.transitioning != true { return }
            defer { gpPlayRequestPending = false }
            if gpPausedForAudioInterruption && (state.state == 1 || state.transitioning == true) { return }
            if isStandaloneMetronomePlaying {
                if state.state == 1 { call("pause") }
                return
            }
            if loopSelection.isDragging && (state.state == 1 || state.transitioning == true) {
                // A queued pre-preview acknowledgement must not restart audio or the stage clock.
                pause()
                return
            }
            isPlaying = state.state == 1 || state.transitioning == true
            if isPlaying { lastStageTransport = .gp }
            if gpStagesEnabled {
                let scorePlaying = state.state == 1 && (state.scorePlaying ?? (state.transitioning != true))
                gpProgress.setPlaying(scorePlaying, now: ProcessInfo.processInfo.systemUptime)
            }
            if state.state == 1 {
                if !nativeBackingPlaybackRequested {
                    nativeBackingAnchorMilliseconds = position.currentTime
                    nativeBackingStarted = false
                }
                nativeBackingPlaybackRequested = true
            } else {
                nativeBackingPlaybackRequested = false
                nativeBackingStarted = false
                nativeBackingPlayer.pause()
            }
            updatePracticeClock(isPlaying: isPlaying)
        case .playerFinished:
            gpPlayRequestPending = false
            isPlaying = false
            nativeBackingPlaybackRequested = false
            nativeBackingStarted = false
            nativeBackingPlayer.pause()
            updatePracticeClock(isPlaying: false)
        case .rangeLoopCompleted:
            recordLoopCompletion()
        case let .backingStream(stream):
            startBackingTransfer(stream)
        case let .backingAudioLoaded(audio):
            do {
                try nativeBackingPlayer.load(data: audio.data, mimeType: audio.mimeType)
                nativeBackingSyncPoints = audio.syncPoints
                nativeBackingPlayer.setRate(effectivePlaybackSpeed)
                nativeBackingPlayer.setVolume(backingVolume)
                appendNativeBackingDiagnostic(
                    String(
                        format: "native-loaded %@ bytes=%ld d=%.2f",
                        audio.mimeType,
                        audio.data.count,
                        nativeBackingPlayer.durationMilliseconds / 1_000
                    )
                )
            } catch {
                errorMessage = "内嵌伴奏原生加载失败：\(error.localizedDescription)"
                appendNativeBackingDiagnostic("native-load-failed \(error.localizedDescription)")
            }
        case let .barHit(bar):
            handle(loopSelection.tap(on: bar))
        case let .pointerDown(bar):
            handle(loopSelection.dragStart(on: bar))
        case let .pointerMove(bar):
            handle(loopSelection.dragUpdate(to: bar))
        case .pointerUp:
            handle(loopSelection.dragEnd())
        case .pointerCancel:
            handle(loopSelection.dragCancel())
        case let .diagnostic(message):
            let compactDiagnostic = compactBackingDiagnostic(message)
            if message.contains("\"stage\":\"typed-probe-") {
                backingProbeDiagnostic = compactDiagnostic
            }
            backingDiagnosticLines.append(compactDiagnostic)
            if backingDiagnosticLines.count > 12 {
                backingDiagnosticLines.removeFirst(backingDiagnosticLines.count - 12)
            }
            // The bridge already journals this event off the main thread. Synchronous
            // NSLog blocked scene updates in the 0.25.59 MetricKit watchdog report.
        case let .error(message):
            gpPlayRequestPending = false
            cancelTransfers()
            loadPhase = nil
            ReproductionStore.shared.record("incident", "gp.error", ["message": message])
            if let operation = reproductionLoad { ReproductionRecorder.shared.end(operation, result: "error: " + message) }
            reproductionLoad = nil
            errorMessage = message
        }
    }

    func receiveBridgeFailure(_ error: Error) {
        gpPlayRequestPending = false
        loadPhase = nil
        errorMessage = "GP 消息解析失败：\(error.localizedDescription)"
    }

    private func synchronizeNativeBacking(to position: GpPlaybackPosition) {
        guard nativeBackingPlayer.isLoaded else { return }
        guard let backingTime = gpBackingTime(
            forPlaybackTime: position.currentTime,
            playbackSpeed: effectivePlaybackSpeed,
            syncPoints: nativeBackingSyncPoints
        ) else { return }
        let isInsideBacking = backingTime >= 0
            && backingTime < nativeBackingPlayer.durationMilliseconds

        if !isInsideBacking {
            nativeBackingPlayer.pause()
            nativeBackingStarted = false
            return
        }
        guard nativeBackingPlaybackRequested, backingEnabled else { return }

        if !nativeBackingStarted {
            guard abs(position.currentTime - nativeBackingAnchorMilliseconds) >= 10 else { return }
            do {
                nativeBackingStarted = try nativeBackingPlayer.play(
                    at: backingTime,
                    rate: effectivePlaybackSpeed,
                    volume: backingVolume
                )
                appendNativeBackingDiagnostic(
                    String(
                        format: "native-play ok=%@ score=%.2f audio=%.2f rate=%.2f volume=%.2f",
                        nativeBackingStarted ? "true" : "false",
                        position.currentTime / 1_000,
                        backingTime / 1_000,
                        effectivePlaybackSpeed,
                        backingVolume
                    )
                )
            } catch {
                nativeBackingPlaybackRequested = false
                errorMessage = "内嵌伴奏原生播放失败：\(error.localizedDescription)"
                appendNativeBackingDiagnostic("native-play-failed \(error.localizedDescription)")
            }
            return
        }

        if position.isSeek == true {
            nativeBackingPlayer.seek(to: backingTime)
        }
    }

    private func appendNativeBackingDiagnostic(_ line: String) {
        backingDiagnosticLines.append(line)
        if backingDiagnosticLines.count > 12 {
            backingDiagnosticLines.removeFirst(backingDiagnosticLines.count - 12)
        }
        ReproductionStore.shared.record("event", "gp.native_audio", ["message": line])
    }

    private func compactBackingDiagnostic(_ message: String) -> String {
        guard
            let data = message.data(using: .utf8),
            let decoded = try? JSONSerialization.jsonObject(with: data),
            let object = decoded as? [String: Any]
        else {
            return message
        }

        let stage = object["stage"] as? String ?? "unknown"
        let paused = object["paused"].map { String(describing: $0) } ?? "-"
        let ended = object["ended"].map { String(describing: $0) } ?? "-"
        let time = (object["currentTime"] as? NSNumber)?.doubleValue ?? 0
        let duration = (object["duration"] as? NSNumber)?.doubleValue ?? 0
        let readyState = object["readyState"].map { String(describing: $0) } ?? "-"
        let networkState = object["networkState"].map { String(describing: $0) } ?? "-"
        let mediaIndex = object["mediaIndex"].map { String(describing: $0) } ?? "-"
        let mediaCount = object["mediaCount"].map { String(describing: $0) } ?? "-"
        let volume = object["volume"].map { String(describing: $0) } ?? "-"
        let muted = object["muted"].map { String(describing: $0) } ?? "-"
        let masterVolume = object["masterVolume"].map { String(describing: $0) } ?? "-"
        let failure = object["rejection"] ?? object["thrown"] ?? object["error"]
        let failureText = failure.flatMap { value in
            value is NSNull ? nil : " err=\(String(describing: value))"
        } ?? ""
        return String(
            format: "%@ i=%@/%@ p=%@ e=%@ t=%.2f d=%.2f rs=%@ ns=%@ v=%@ m=%@ mv=%@%@",
            stage,
            mediaIndex,
            mediaCount,
            paused,
            ended,
            time,
            duration,
            readyState,
            networkState,
            volume,
            muted,
            masterVolume,
            failureText
        )
    }

    private func sendScore(_ data: Data) {
        guard let scoreLoadID else { return }
        call("prepareMetronomeSubdivision", arguments: [metronomeSubdivisionFactor])
        call("setBeatAccents", arguments: [beatAccents.map(\.rawValue)])
        call("prepareTrackTimbres", arguments: [pendingProfile.trackTimbres.map { [$0.key, $0.value] }])
        guard data.count > GpScoreTransfer.blockSize else {
            loadPhase = .parsing
            call("loadScore", arguments: [data.base64EncodedString(), scoreLoadID])
            return
        }
        guard let webView else {
            receive(.error("谱面页面尚未就绪，请重新打开曲谱。"))
            return
        }
        loadPhase = .sending(0, data.count)
        scoreTransfer = Task { [weak self] in
            do {
                try await GpScoreTransfer.send(data, id: scoreLoadID, web: webView) { done in
                    guard self?.scoreLoadID == scoreLoadID else { return }
                    self?.loadPhase = done < data.count ? .sending(done, data.count) : .parsing
                }
                guard !Task.isCancelled, self?.scoreLoadID == scoreLoadID else { return }
                self?.scoreTransfer = nil
            } catch {
                guard !Task.isCancelled, self?.scoreLoadID == scoreLoadID else { return }
                self?.receive(.error("曲谱传输失败：\(error.localizedDescription)"))
            }
        }
    }

    private func refreshLoadPhase() {
        guard loadPhase != nil, backingTransfer == nil, score != nil else { return }
        if renderMetrics == nil { loadPhase = .drawing }
        else if !playerReady { loadPhase = .preparingPlayer }
        else { loadPhase = nil }
    }

    private func cancelTransfers() {
        if scoreTransfer != nil, let scoreLoadID {
            webView?.evaluateJavaScript("window.riffloop?.discardScoreTransfer?.('\(scoreLoadID)')", completionHandler: nil)
        }
        scoreTransfer?.cancel()
        scoreTransfer = nil
        backingTransfer?.cancel()
        backingTransfer = nil
        playerReadyAfterBacking = false
    }

    private func startBackingTransfer(_ stream: GpBackingStream) {
        guard let id = scoreLoadID, let webView else { return }
        backingTransfer?.cancel()
        playerReadyAfterBacking = playerReadyAfterBacking || playerReady
        playerReady = false
        loadPhase = .backing(0, stream.byteLength)
        backingTransfer = Task { [weak self] in
            defer {
                webView.evaluateJavaScript("window.riffloop?.releaseBacking?.('\(id)',\(stream.revision))", completionHandler: nil)
            }
            do {
                let url = try await GpScoreTransfer.receive(stream, id: id, web: webView) { done in
                    self?.loadPhase = .backing(done, stream.byteLength)
                }
                guard !Task.isCancelled, let self, self.scoreLoadID == id else {
                    try? FileManager.default.removeItem(at: url)
                    return
                }
                do { try self.nativeBackingPlayer.load(fileAt: url) }
                catch { try? FileManager.default.removeItem(at: url); throw error }
                self.nativeBackingSyncPoints = stream.syncPoints
                self.nativeBackingPlayer.setRate(self.effectivePlaybackSpeed)
                self.nativeBackingPlayer.setVolume(self.backingVolume)
            } catch {
                guard !Task.isCancelled, self?.scoreLoadID == id else { return }
                self?.errorMessage = "内嵌伴奏加载失败：\(error.localizedDescription)"
                ReproductionStore.shared.record("incident", "gp.backing_stream_failed", ["message": error.localizedDescription])
            }
            guard !Task.isCancelled, let self, self.scoreLoadID == id else { return }
            self.backingTransfer = nil
            if self.playerReadyAfterBacking {
                self.playerReadyAfterBacking = false
                self.receive(.playerReady)
            }
            self.refreshLoadPhase()
        }
    }

    @discardableResult
    private func sendBundledSoundFont() -> Bool {
        guard !didSendSoundFont else { return true }
        guard
            let url = Bundle.main.url(
                forResource: "sonivox",
                withExtension: "sf3",
                subdirectory: "GpWeb/soundfont"
            ),
            let data = try? Data(contentsOf: url)
        else {
            errorMessage = "GP 音色资源缺失，请重新安装应用。"
            return false
        }

        didSendSoundFont = true
        call("loadSoundFont", arguments: [data.base64EncodedString()])
        return true
    }

    private func handle(_ action: GpLoopSelectionAction) {
        defer { if action != .none { reproductionSnapshot() } }
        switch action {
        case .none:
            break
        case let .seek(bar):
            let tick = bar.seekTick ?? bar.startTick
            if rangeLoopingEnabled, let range = loopRange,
               !(range.startTick ..< range.endTick).contains(tick) {
                // A tap (including dismissing a panel over the score) cannot disarm stage practice.
                if gpStagesEnabled || speedLadderEnabled {
                    ReproductionStore.shared.record("action", "gp.stage_outside_tap_ignored", ["tick": String(tick)])
                    return
                }
                setRangeLoopingEnabled(false)
            }
            selectedBar = bar
            seek(to: tick, userInitiated: true)
        case let .selectStart(range):
            pause()
            // Keep the committed state, matching WebKit's previewRange/cancelRangePreview.
            // Only a completed gesture replaces A/B or resets the stage's budget.
            loopPreview = range
            loopSelectionMessage = "已选起始音符 · 拖动选择终止音符，松手确认"
            call(
                "previewRange",
                arguments: [range.firstBar, range.lastBar, range.startTick, range.endTick]
            )
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case let .updatePreview(range):
            loopPreview = range
            call(
                "previewRange",
                arguments: [range.firstBar, range.lastBar, range.startTick, range.endTick]
            )
        case let .commit(range):
            loopPreview = nil
            loopRange = range
            gpRangeStartTempo = nil
            rangeLoopingEnabled = true
            wholeSongLoopingEnabled = false
            completedLoops = 0
            if gpStagesEnabled {
                gpProgress.restartCurrentStage()
                applyEffectivePlaybackSpeed()
            } else {
                // Preserve the legacy ladder's committed-reselection behavior, not its early preview reset.
                restoreSpeedBeforeLadder(reason: "range_reselected")
            }
            call(
                "commitRange",
                arguments: [range.firstBar, range.lastBar, range.startTick, range.endTick]
            )
            call("setCountInAccents", arguments: [countInAccents.map(\.rawValue)])
            call("setCountInVolume", arguments: [effectiveCountInVolume])
            loopSelectionMessage = "已按音符循环第 \(range.firstBar + 1)–\(range.lastBar + 1) 小节内选定范围"
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            saveProfile()
        case .cancelSelection:
            loopPreview = nil
            loopSelectionMessage = nil
            call("cancelRangePreview")
        }
    }

    private func applyPendingProfile(to metadata: GpScoreMetadata) {
        let validTrackIndices = Set(metadata.tracks.map(\.index))
        displayedTrack = validTrackIndices.contains(pendingProfile.displayedTrack)
            ? pendingProfile.displayedTrack
            : (metadata.tracks.first?.index ?? 0)
        mutedTracks = pendingProfile.mutedTracks.intersection(validTrackIndices)
        soloTrack = pendingProfile.soloTrack.flatMap { validTrackIndices.contains($0) ? $0 : nil }
        trackVolumes = pendingProfile.trackVolumes.mapValues { PracticeAudioVolume.clamp($0) }.filter { validTrackIndices.contains($0.key) }
        let timbreTrackIndices = Set(metadata.tracks.filter { $0.canChangeTimbre == true }.map(\.index))
        trackTimbres = pendingProfile.trackTimbres.filter {
            timbreTrackIndices.contains($0.key) && GpTrackTimbre(rawValue: $0.value) != nil
        }
        scoreZoom = pendingProfile.scoreZoom.isFinite ? min(max(pendingProfile.scoreZoom, 0.8), 1.5) : 1
        playbackSpeed = pendingProfile.playbackSpeed.isFinite ? pendingProfile.playbackSpeed : 1
        let bpmRange = gpCustomBaseBpmRange(originalBpm: metadata.initialBpm ?? 120)
        baseBpm = min(
            max(pendingProfile.baseBpm ?? metadata.initialBpm ?? 120, bpmRange.lowerBound),
            bpmRange.upperBound
        )
        playbackSpeed = min(max(playbackSpeed, practiceSpeedRange.lowerBound), practiceSpeedRange.upperBound)
        standaloneBpm = min(300, max(30, pendingProfile.standaloneBpm ?? 120))
        let initial = TempoStagePlan.initial(bpm: Int(practiceStartBpm.rounded()), unit: .loops, range: stageBpmRange)
        gpStages = pendingProfile.gpStages.flatMap { $0.valid(in: 30...300, timedOnly: false) ? $0 : nil } ?? initial
        for index in gpStages.stages.indices {
            gpStages.stages[index].bpm = min(stageBpmRange.upperBound, max(stageBpmRange.lowerBound, gpStages.stages[index].bpm))
        }
        standaloneStages = pendingProfile.standaloneStages.flatMap { $0.valid(in: 30...300, timedOnly: true) ? $0 : nil }
            ?? .initial(bpm: Int(standaloneBpm), unit: .seconds)
        hasGpPlan = pendingProfile.gpStages?.valid(in: 30...300, timedOnly: false) == true
        hasStandalonePlan = pendingProfile.standaloneStages?.valid(in: 30...300, timedOnly: true) == true
        standaloneGap = pendingProfile.standaloneGap.flatMap { $0.valid ? $0 : nil } ?? .init()
        standaloneStagesEnabled = pendingProfile.standaloneStagesEnabled ?? false
        standaloneBeatsPerMeasure = min(16, max(1, pendingProfile.standaloneBeatsPerMeasure ?? 4))
        standaloneVolume = PracticeAudioVolume.clamp(pendingProfile.standaloneVolume ?? 1)
        standaloneSubdivisionFactor = [1, 2, 4, 8].contains(pendingProfile.standaloneSubdivisionFactor ?? 1)
            ? (pendingProfile.standaloneSubdivisionFactor ?? 1) : 1
        let savedStandaloneAccents = pendingProfile.standaloneBeatAccents ?? []
        standaloneBeatAccents = (0..<standaloneBeatsPerMeasure).map { index in
            savedStandaloneAccents.indices.contains(index) ? savedStandaloneAccents[index] : (index == 0 ? .strong : .normal)
        }
        masterVolume = PracticeAudioVolume.clamp(pendingProfile.masterVolume)
        backingVolume = PracticeAudioVolume.clamp(pendingProfile.backingVolume)
        synthEnabled = pendingProfile.synthEnabled
        backingEnabled = pendingProfile.backingEnabled
        metronomeEnabled = pendingProfile.metronomeEnabled
        metronomeVolume = PracticeAudioVolume.clamp(pendingProfile.metronomeVolume)
        countInAccents = (0..<max(1, metadata.beatsPerMeasure ?? 4)).map { index in
            pendingProfile.countInAccents.indices.contains(index) ? pendingProfile.countInAccents[index] : (index == 0 ? .strong : .normal)
        }
        countInEnabled = pendingProfile.countInEnabled
        metronomeSubdivisionFactor = [1, 2, 4, 8].contains(pendingProfile.metronomeSubdivisionFactor)
            ? pendingProfile.metronomeSubdivisionFactor
            : 1
        beatAccents = pendingProfile.beatAccents.isEmpty
            ? defaultGpBeatAccents(beatsPerMeasure: metadata.beatsPerMeasure ?? 4)
            : pendingProfile.beatAccents
        wholeSongLoopingEnabled = pendingProfile.wholeSongLoopingEnabled
        loopCountInEnabled = pendingProfile.loopCountInEnabled
        speedLadderEnabled = pendingProfile.speedLadderEnabled
        speedLadderTarget = min(max(pendingProfile.speedLadderTarget, playbackSpeed), practiceSpeedRange.upperBound)
        loopsPerSpeedStep = min(max(pendingProfile.loopsPerSpeedStep, 1), 10)
        speedLadderStep = min(max(pendingProfile.speedLadderStep, 0.01), 0.25)
        totalPracticeMilliseconds = max(0, pendingProfile.totalPracticeMilliseconds)
        totalCompletedLoops = max(0, pendingProfile.totalCompletedLoops)
        highestPracticeSpeed = max(playbackSpeed, pendingProfile.highestPracticeSpeed)
        loopRange = pendingProfile.loopRange.flatMap { range in
            range.firstBar >= 0 && range.lastBar < metadata.bars && range.endTick > range.startTick
                ? range
                : nil
        }
        rangeLoopingEnabled = loopRange != nil
            && pendingProfile.rangeLoopingEnabled
            && !wholeSongLoopingEnabled
        if speedLadderEnabled, rangeLoopingEnabled {
            speedLadderBaseSpeed = playbackSpeed
        } else {
            speedLadderEnabled = false
            speedLadderBaseSpeed = nil
        }

        restoreGpRecoveryIfCompatible(with: metadata)
        applyCurrentSettings(to: metadata)
    }

    private func restoreGpRecoveryIfCompatible(with metadata: GpScoreMetadata) {
        guard let pending = pendingGpRecovery else { return }
        pendingGpRecovery = nil
        let saved = pending.snapshot
        let rangeTempo = saved.rangeStartTempo.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let stageBounds = gpCustomBaseBpmRange(originalBpm: rangeTempo ?? originalBaseBpm)
        let recoveredStageRange = Int(stageBounds.lowerBound)...Int(stageBounds.upperBound)
        guard pending.loadID == scoreLoadID, pending.loadID != nil, saved.fileName == currentFileName,
              currentScoreDigest == saved.scoreDigest,
              saved.metadata.bars == metadata.bars,
              saved.metadata.initialBpm == metadata.initialBpm,
              saved.metadata.beatsPerMeasure == metadata.beatsPerMeasure,
              saved.metadata.beatUnit == metadata.beatUnit,
              saved.playbackSpeed.isFinite, practiceSpeedRange.contains(saved.playbackSpeed),
              !saved.rangeEnabled || (saved.range != nil && !saved.wholeSongEnabled),
              !saved.stagesEnabled || (saved.rangeEnabled && !saved.legacyEnabled && pendingProfile.gpStages == saved.plan &&
                  saved.plan.valid(in: recoveredStageRange, timedOnly: false) && saved.plan.stages.indices.contains(saved.progress.index)),
              !saved.legacyEnabled || (saved.rangeEnabled && saved.legacyBaseSpeed.map {
                  $0.isFinite && practiceSpeedRange.contains($0)
              } == true)
        else { return }
        if let range = saved.range {
            guard range.firstBar >= 0, range.lastBar >= range.firstBar, range.lastBar < metadata.bars,
                  range.startTick.isFinite, range.endTick.isFinite, range.startTick >= 0,
                  range.endTick > range.startTick, saved.endTick.isFinite, saved.endTick > 0,
                  range.endTick <= saved.endTick else { return }
        }
        loopRange = saved.range
        rangeLoopingEnabled = saved.rangeEnabled
        wholeSongLoopingEnabled = saved.wholeSongEnabled
        playbackSpeed = saved.playbackSpeed
        speedLadderEnabled = saved.legacyEnabled
        speedLadderBaseSpeed = saved.legacyBaseSpeed
        completedLoops = max(0, saved.completedLoops)
        if saved.stagesEnabled {
            gpStages = saved.plan
            gpProgress = saved.progress
            gpProgress.setPlaying(false, now: ProcessInfo.processInfo.systemUptime)
            gpRangeStartTempo = rangeTempo
        }
        gpStagesEnabled = saved.stagesEnabled
        lastStageTransport = saved.lastStageTransport
        // applyCurrentSettings restores A/B and tempo. Playback still requires a user tap.
        ReproductionStore.shared.record("action", "gp.recovery_practice_restored", [
            "stages": String(gpStagesEnabled), "stage": String(gpProgress.index + 1),
            "range": String(rangeLoopingEnabled), "legacy": String(speedLadderEnabled)
        ])
    }

    private func applyCurrentSettings(to metadata: GpScoreMetadata) {
        if beatAccents.isEmpty {
            beatAccents = defaultGpBeatAccents(beatsPerMeasure: metadata.beatsPerMeasure ?? 4)
        }
        call("setScoreZoom", arguments: [scoreZoom])
        call("showTracks", arguments: [[displayedTrack]])
        call("setBeatAccents", arguments: [beatAccents.map(\.rawValue)])
        applyPlayerSettings()
    }

    private func applyPlayerSettings() {
        call("setPlaybackSpeed", arguments: [effectivePlaybackSpeed])
        call("setMasterVolume", arguments: [masterVolume])
        call("setBackingVolume", arguments: [backingVolume])
        call("setSynthEnabled", arguments: [synthEnabled])
        call("setBackingEnabled", arguments: [backingEnabled])
        call("setMetronomeVolume", arguments: [metronomeEnabled ? metronomeVolume : 0])
        call("setLoopCountInEnabled", arguments: [loopCountInEnabled])
        call("setCountInAccents", arguments: [countInAccents.map(\.rawValue)])
        call("setCountInVolume", arguments: [effectiveCountInVolume])
        for index in mutedTracks { call("setTrackMute", arguments: [index, true]) }
        if let soloTrack { call("setTrackSolo", arguments: [soloTrack, true]) }
        for (index, volume) in trackVolumes {
            call("setTrackVolume", arguments: [index, volume])
        }
        if let range = loopRange {
            call(
                "commitRange",
                arguments: [range.firstBar, range.lastBar, range.startTick, range.endTick]
            )
            call("setRangeLoopingEnabled", arguments: [rangeLoopingEnabled])
        } else {
            rangeLoopingEnabled = false
        }
        call("setWholeSongLoopingEnabled", arguments: [wholeSongLoopingEnabled])
    }

    private var effectiveCountInVolume: Double {
        countInEnabled || (rangeLoopingEnabled && loopCountInEnabled) ? countInVolume : 0
    }

    private func applyEffectivePlaybackSpeed() {
        let speed = effectivePlaybackSpeed
        nativeBackingPlayer.setRate(speed)
        call("setPlaybackSpeed", arguments: [speed])
    }

    private func restoreSpeedBeforeLadder(reason: String) {
        let hadCustomStages = gpStagesEnabled
        if hadCustomStages {
            reproductionSnapshot()
            ReproductionStore.shared.record("action", "gp.stages_disabled", ["reason": reason])
        }
        gpStagesEnabled = false
        gpProgress = LoopStageProgress()
        let restoredSpeed = min(max(speedLadderBaseSpeed ?? playbackSpeed,
            practiceSpeedRange.lowerBound), practiceSpeedRange.upperBound)
        speedLadderEnabled = false
        speedLadderBaseSpeed = nil
        guard restoredSpeed != playbackSpeed || hadCustomStages else { return }
        playbackSpeed = restoredSpeed
        applyEffectivePlaybackSpeed()
    }

    private func recordLoopCompletion() {
        guard rangeLoopingEnabled, loopRange != nil, isPlaying,
              !isStandaloneMetronomePlaying, !loopSelection.isDragging else { return }
        totalCompletedLoops += 1
        if gpStagesEnabled {
            let previous = gpProgress.index
            let now = ProcessInfo.processInfo.systemUptime
            gpProgress.finishLoop(in: gpStages, now: now)
            if loopCountInEnabled { gpProgress.setPlaying(false, now: now) }
            completedLoops += 1
            if previous != gpProgress.index { applyEffectivePlaybackSpeed() }
        } else {
            let update = speedAfterCompletedLoop(
                currentSpeed: playbackSpeed, targetSpeed: speedLadderTarget, previousCompletedLoops: completedLoops,
                enabled: speedLadderEnabled, loopsPerStep: loopsPerSpeedStep, speedStep: speedLadderStep
            )
            completedLoops = update.completedLoops
            if update.playbackSpeed != playbackSpeed {
                playbackSpeed = update.playbackSpeed
                highestPracticeSpeed = max(highestPracticeSpeed, playbackSpeed)
                applyEffectivePlaybackSpeed()
            }
        }
        if loopCountInEnabled {
            call("restartRangeWithCountIn")
        }
        saveProfile()
    }

    private func updatePracticeClock(isPlaying: Bool) {
        if isPlaying {
            if playbackStartedAt == nil { playbackStartedAt = Date() }
            return
        }
        guard let playbackStartedAt else { return }
        let elapsed = Int64(max(0, Date().timeIntervalSince(playbackStartedAt) * 1_000))
        self.playbackStartedAt = nil
        sessionPracticeMilliseconds += elapsed
        totalPracticeMilliseconds += elapsed
        saveProfile()
    }

    private func saveProfile() {
        // loadScore temporarily clears BPM and position before scoreLoaded applies
        // the saved profile. Scene/exit callbacks must never persist that placeholder.
        guard let currentFileName, didApplyPendingProfile else { return }
        try? settingsStore.save(
            GpPracticeProfile(
                gpStages: hasGpPlan ? gpStages : nil,
                standaloneStages: hasStandalonePlan ? standaloneStages : nil,
                standaloneGap: standaloneGap,
                standaloneStagesEnabled: standaloneStagesEnabled,
                standaloneBpm: standaloneBpm,
                standaloneBeatsPerMeasure: standaloneBeatsPerMeasure,
                standaloneVolume: standaloneVolume,
                standaloneSubdivisionFactor: standaloneSubdivisionFactor,
                standaloneBeatAccents: standaloneBeatAccents,
                scoreZoom: scoreZoom,
                playbackSpeed: playbackSpeed,
                baseBpm: baseBpm,
                lastPositionTick: pendingResumeTick ?? resumeAwaitingPosition ?? (position.currentTick.isFinite ? max(0, position.currentTick) : 0),
                displayedTrack: displayedTrack,
                mutedTracks: mutedTracks,
                soloTrack: soloTrack,
                trackVolumes: trackVolumes,
                trackTimbres: trackTimbres,
                loopRange: loopRange,
                masterVolume: masterVolume,
                backingVolume: backingVolume,
                synthEnabled: synthEnabled,
                backingEnabled: backingEnabled,
                metronomeEnabled: metronomeEnabled,
                metronomeVolume: metronomeVolume,
                countInAccents: countInAccents,
                countInEnabled: countInEnabled,
                countInVolume: countInVolume,
                metronomeSubdivisionFactor: metronomeSubdivisionFactor,
                beatAccents: beatAccents,
                rangeLoopingEnabled: rangeLoopingEnabled,
                wholeSongLoopingEnabled: wholeSongLoopingEnabled,
                loopCountInEnabled: loopCountInEnabled,
                speedLadderEnabled: speedLadderEnabled,
                speedLadderTarget: speedLadderTarget,
                loopsPerSpeedStep: loopsPerSpeedStep,
                speedLadderStep: speedLadderStep,
                totalPracticeMilliseconds: totalPracticeMilliseconds,
                totalCompletedLoops: totalCompletedLoops,
                highestPracticeSpeed: highestPracticeSpeed
            ),
            kind: .guitarPro,
            fileName: currentFileName
        )
        lastProfileSaveDate = Date()
    }

    private func call(_ function: String, arguments: [Any] = [], diagnosticOnly: Bool = false) {
        // Native cleanup still runs while WebContent is unavailable. Settings are
        // sent again by the ready/scoreLoaded flow once the replacement page exists.
        guard rendererReady else {
            if function == "play" { gpPlayRequestPending = false }
            return
        }
        // Binary load arguments are already preserved as material snapshots; never duplicate base64 in the journal.
        let safeArguments = function == "loadScore" || function == "loadSoundFont"
            ? "binary omitted; see materials" : String(describing: arguments)
        let operation = ReproductionRecorder.shared.begin("gp.command." + function, details: ["arguments": safeArguments, "loadID": reproductionLoad ?? "none"])
        guard let webView else {
            if function == "play" { gpPlayRequestPending = false }
            ReproductionRecorder.shared.end(operation, result: "not_dispatched: webview_missing")
            return
        }

        let commandLoadID = scoreLoadID
        let commandPlayID = gpPlayRequestID
        do {
            let data = try JSONSerialization.data(withJSONObject: arguments)
            guard let json = String(data: data, encoding: .utf8) else { return }
            let functionData = try JSONSerialization.data(withJSONObject: [function])
            guard let functionJSON = String(data: functionData, encoding: .utf8) else { return }
            let script = """
                (() => {
                    const name = \(functionJSON)[0];
                    try {
                        const bridge = window.riffloop;
                        if (!bridge) {
                            return { ok: false, message: "window.riffloop 尚未加载" };
                        }
                        const command = bridge[name];
                        if (typeof command !== "function") {
                            return { ok: false, message: `命令不存在：${name}` };
                        }
                        const value = command.apply(null, \(json));
                        if (name === "play") return { ok: true, accepted: value !== false };
                        return { ok: true };
                    } catch (error) {
                        return {
                            ok: false,
                            message: String(error?.stack || error?.message || error)
                        };
                    }
                })()
                """
            webView.evaluateJavaScript(script) { [weak self] result, error in
                ReproductionRecorder.shared.end(operation, result: error?.localizedDescription ?? String(describing: result))
                guard !diagnosticOnly else { return }
                Task { @MainActor [weak self] in
                    guard self?.scoreLoadID == commandLoadID else { return }
                    if function == "play" && self?.gpPlayRequestID != commandPlayID { return }
                    if let error {
                        ReproductionStore.shared.record("incident", "gp.command_failed", [
                            "command": function,
                            "message": error.localizedDescription,
                        ])
                        self?.reportCommandFailure(function, message: error.localizedDescription)
                        return
                    }
                    guard let result = result as? [String: Any] else { return }
                    if function == "play", result["accepted"] as? Bool == false {
                        self?.gpPlayRequestID = nil
                        self?.gpPlayRequestPending = false
                    }
                    guard result["ok"] as? Bool == false else { return }
                    let message = result["message"] as? String ?? "未知 JavaScript 异常"
                    ReproductionStore.shared.record("incident", "gp.command_failed", [
                        "command": function,
                        "message": message,
                    ])
                    self?.reportCommandFailure(function, message: message)
                }
            }
        } catch {
            ReproductionRecorder.shared.end(operation, result: "encoding_failed: " + error.localizedDescription)
            guard !diagnosticOnly else { return }
            ReproductionStore.shared.record("incident", "gp.command_failed", [
                "command": function,
                "message": "编码失败：" + error.localizedDescription,
            ])
            reportCommandFailure(function, message: error.localizedDescription)
        }
    }
    private func reportCommandFailure(_ function: String, message: String) {
        if function == "play" {
            gpPlayRequestID = nil
            gpPlayRequestPending = false
        }
        let detail = "GP 命令 \(function) 执行失败：\(message)"
        if loadPhase != nil && (function == "loadScore" || function == "loadSoundFont") {
            receive(.error(detail))
        } else {
            errorMessage = detail
        }
    }

    func reproductionSnapshot() {
        let store = ReproductionStore.shared
        var state: [String: String] = [:]
        state["gp.rendererReady"] = store.encoded(rendererReady)
        state["gp.playerReady"] = store.encoded(playerReady)
        state["gp.currentFileName"] = store.encoded(currentFileName)
        state["gp.scoreLoadID"] = scoreLoadID ?? ""
        state["gp.sourceDigest"] = currentScoreDigest?.map { String(format: "%02x", $0) }.joined() ?? ""
        state["gp.recentDiagnostics"] = store.encoded(backingDiagnosticLines)
        state["gp.position"] = store.encoded(position)
        state["gp.isPlaying"] = store.encoded(isPlaying)
        state["gp.scoreZoom"] = store.encoded(scoreZoom)
        state["gp.playbackSpeed"] = store.encoded(playbackSpeed)
        state["gp.baseBpm"] = store.encoded(baseBpm)
        state["gp.displayedTrack"] = store.encoded(displayedTrack)
        state["gp.mutedTracks"] = store.encoded(mutedTracks)
        state["gp.soloTrack"] = store.encoded(soloTrack)
        state["gp.trackVolumes"] = store.encoded(trackVolumes)
        state["gp.masterVolume"] = store.encoded(masterVolume)
        state["gp.backingVolume"] = store.encoded(backingVolume)
        state["gp.synthEnabled"] = store.encoded(synthEnabled)
        state["gp.backingEnabled"] = store.encoded(backingEnabled)
        state["gp.metronomeEnabled"] = store.encoded(metronomeEnabled)
        state["gp.metronomeVolume"] = store.encoded(metronomeVolume)
        state["gp.countInEnabled"] = store.encoded(countInEnabled)
        state["gp.countInVolume"] = store.encoded(countInVolume)
        state["gp.metronomeSubdivisionFactor"] = store.encoded(metronomeSubdivisionFactor)
        state["gp.beatAccents"] = store.encoded(beatAccents)
        state["gp.loopRange"] = store.encoded(loopRange)
        state["gp.loopPreview"] = store.encoded(loopPreview)
        state["gp.rangeLoopingEnabled"] = store.encoded(rangeLoopingEnabled)
        state["gp.wholeSongLoopingEnabled"] = store.encoded(wholeSongLoopingEnabled)
        state["gp.loopCountInEnabled"] = store.encoded(loopCountInEnabled)
        state["gp.speedLadderEnabled"] = store.encoded(speedLadderEnabled)
        let stage = stageReadout(for: .gp)
        state["gp.stagesEnabled"] = store.encoded(gpStagesEnabled)
        state["gp.stagesPlan"] = store.encoded(gpStages)
        state["gp.stageIndex"] = store.encoded(stage.index)
        state["gp.stageCount"] = store.encoded(stage.count)
        state["gp.stageBpm"] = store.encoded(stage.bpm)
        state["gp.stageUnit"] = store.encoded(stage.unit)
        state["gp.stageRemaining"] = store.encoded(stage.remaining)
        state["gp.stageRounds"] = store.encoded(gpProgress.rounds)
        state["gp.stageClockRunning"] = store.encoded(gpProgress.clockRunning)
        state["gp.stageOrder"] = store.encoded(gpStages.order)
        state["gp.rangeStartTempo"] = store.encoded(gpRangeStartTempo)
        state["gp.rangeSelectionDragging"] = store.encoded(loopSelection.isDragging)
        state["gp.speedLadderTarget"] = store.encoded(speedLadderTarget)
        state["gp.loopsPerSpeedStep"] = store.encoded(loopsPerSpeedStep)
        state["gp.speedLadderStep"] = store.encoded(speedLadderStep)
        state["gp.completedLoops"] = store.encoded(completedLoops)
        state["gp.errorMessage"] = store.encoded(errorMessage)
        store.update(state)
    }

}
