import AVFoundation
import Foundation
import Synchronization
import os

/// Pure-Swift procedural Christmas music box / celesta synthesizer.
/// Renders a gentle looping duet of *Silent Night* and *We Wish You a Merry Christmas*
/// using an `AVAudioEngine` + `AVAudioSourceNode` with zero external audio assets,
/// zero heap allocations inside the real-time audio callback, and graceful fallback
/// if audio session setup fails (e.g. LiveContainer / restricted simulator environments).
public final class MusicBoxSynthesizer: @unchecked Sendable {
    private struct NoteEvent {
        let timeSeconds: Double
        let midiNote: UInt8
        let velocity: Float
        let pan: Float
    }

    private struct MusicBoxVoice {
        var active: Bool = false
        var phase: Double = 0.0
        var phaseIncrement: Double = 0.0
        var amplitude: Float = 0.0
        var gainLeft: Float = 0.0
        var gainRight: Float = 0.0
        var attackProgress: Float = 0.0
        var attackStep: Float = 0.007
        var env1: Float = 0.0
        var env2: Float = 0.0
        var env3: Float = 0.0
        var env5: Float = 0.0
        var envPluck: Float = 0.0
        var decay1: Float = 0.9999
        var decay2: Float = 0.9998
        var decay3: Float = 0.9996
        var decay5: Float = 0.9992
        var decayPluck: Float = 0.997
    }

    /// Lock-free real-time render state exclusively mutated by the CoreAudio render callback,
    /// receiving control signals solely through hardware atomics.
    private final class RenderState: @unchecked Sendable {
        static let maxVoices = 24
        static let delayCapacity = 32_768
        static let masterVolume: Float = 0.16

        let isEnabledAtomic = Atomic<Bool>(false)
        let resetRequestedAtomic = Atomic<Bool>(true)

        private let sampleRate: Double
        private let invSampleRate: Double
        private let loopDurationSeconds: Double

        private let eventsBase: UnsafeMutablePointer<NoteEvent>
        private let eventCount: Int
        private let voicesBase: UnsafeMutablePointer<MusicBoxVoice>
        private let delayLeftBase: UnsafeMutablePointer<Float>
        private let delayRightBase: UnsafeMutablePointer<Float>

        private var playheadSeconds: Double = 0.0
        private var nextEventIndex: Int = 0
        private var fadeGain: Float = 0.0
        private var delayWriteIndex: Int = 0
        private var delayTapLeftSamples: Int
        private var delayTapRightSamples: Int
        private var feedbackLowpassLeft: Float = 0.0
        private var feedbackLowpassRight: Float = 0.0
        private let lowpassCoeff: Float

        init(sampleRate: Double, events: [NoteEvent], loopDurationSeconds: Double) {
            let safeRate = max(sampleRate, 8_000.0)
            self.sampleRate = safeRate
            self.invSampleRate = 1.0 / safeRate
            self.loopDurationSeconds = max(loopDurationSeconds, 1.0)

            self.eventCount = events.count
            self.eventsBase = UnsafeMutablePointer<NoteEvent>.allocate(capacity: max(events.count, 1))
            for index in 0..<events.count {
                self.eventsBase.advanced(by: index).initialize(to: events[index])
            }

            self.voicesBase = UnsafeMutablePointer<MusicBoxVoice>.allocate(capacity: Self.maxVoices)
            for index in 0..<Self.maxVoices {
                self.voicesBase.advanced(by: index).initialize(to: MusicBoxVoice())
            }

            self.delayLeftBase = UnsafeMutablePointer<Float>.allocate(capacity: Self.delayCapacity)
            self.delayRightBase = UnsafeMutablePointer<Float>.allocate(capacity: Self.delayCapacity)
            self.delayLeftBase.initialize(repeating: 0.0, count: Self.delayCapacity)
            self.delayRightBase.initialize(repeating: 0.0, count: Self.delayCapacity)

            let maxTap = Self.delayCapacity - 2
            self.delayTapLeftSamples = min(max(Int(safeRate * 0.245), 1), maxTap)
            self.delayTapRightSamples = min(max(Int(safeRate * 0.335), 1), maxTap)

            // Gentle one-pole damping (~2.8 kHz) inside stereo echo feedback path
            let cutoffHz = 2800.0
            let alpha = 1.0 - exp(-2.0 * Double.pi * cutoffHz / safeRate)
            self.lowpassCoeff = Float(min(max(alpha, 0.02), 0.85))
        }

        deinit {
            if eventCount > 0 {
                eventsBase.deinitialize(count: eventCount)
            }
            eventsBase.deallocate()
            voicesBase.deinitialize(count: Self.maxVoices)
            voicesBase.deallocate()
            delayLeftBase.deinitialize(count: Self.delayCapacity)
            delayLeftBase.deallocate()
            delayRightBase.deinitialize(count: Self.delayCapacity)
            delayRightBase.deallocate()
        }

        private func resetRenderMemory() {
            playheadSeconds = 0.0
            nextEventIndex = 0
            fadeGain = 0.0
            delayWriteIndex = 0
            feedbackLowpassLeft = 0.0
            feedbackLowpassRight = 0.0
            for index in 0..<Self.maxVoices {
                voicesBase[index].active = false
            }
            delayLeftBase.update(repeating: 0.0, count: Self.delayCapacity)
            delayRightBase.update(repeating: 0.0, count: Self.delayCapacity)
        }

        private func triggerVoice(event: NoteEvent) {
            var chosenIndex = -1
            var quietestEnergy: Float = .greatestFiniteMagnitude

            for index in 0..<Self.maxVoices {
                if !voicesBase[index].active {
                    chosenIndex = index
                    break
                }
                let energy = voicesBase[index].env1 * voicesBase[index].amplitude
                if energy < quietestEnergy {
                    quietestEnergy = energy
                    chosenIndex = index
                }
            }
            guard chosenIndex >= 0 else { return }

            let midi = Double(event.midiNote)
            let frequencyHz = 440.0 * pow(2.0, (midi - 69.0) / 12.0)
            let twoPi = Double.pi * 2.0

            // Natural music-box tine decay: lower notes bloom longer, higher chimes sparkle concisely
            let baseTau = min(max(1.75 * pow(0.968, midi - 60.0), 0.62), 2.35)
            let tau2 = baseTau * 0.56
            let tau3 = baseTau * 0.31
            let tau5 = baseTau * 0.14
            let tauPluck = 0.011

            let attackSamples = max(1.0, sampleRate * 0.0032)
            let clampedPan = min(max(event.pan, -0.8), 0.8)
            let panAngle = (clampedPan + 1.0) * (Float.pi * 0.25)

            var voice = MusicBoxVoice()
            voice.active = true
            voice.phase = 0.0
            voice.phaseIncrement = twoPi * frequencyHz * invSampleRate
            voice.amplitude = event.velocity
            voice.gainLeft = cos(panAngle)
            voice.gainRight = sin(panAngle)
            voice.attackProgress = 0.0
            voice.attackStep = Float(1.0 / attackSamples)
            voice.env1 = 1.0
            voice.env2 = 1.0
            voice.env3 = 1.0
            voice.env5 = 1.0
            voice.envPluck = 1.0
            voice.decay1 = Float(exp(-invSampleRate / baseTau))
            voice.decay2 = Float(exp(-invSampleRate / tau2))
            voice.decay3 = Float(exp(-invSampleRate / tau3))
            voice.decay5 = Float(exp(-invSampleRate / tau5))
            voice.decayPluck = Float(exp(-invSampleRate / tauPluck))

            voicesBase[chosenIndex] = voice
        }

        func render(
            isSilence: UnsafeMutablePointer<ObjCBool>,
            frameCount: Int,
            audioBufferList: UnsafeMutablePointer<AudioBufferList>
        ) {
            let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard frameCount > 0, !buffers.isEmpty else {
                isSilence.pointee = true
                return
            }

            if resetRequestedAtomic.exchange(false, ordering: .relaxed) {
                resetRenderMemory()
            }

            let targetActive = isEnabledAtomic.load(ordering: .relaxed)
            if !targetActive && fadeGain <= 1e-5 {
                for buffer in buffers {
                    if let data = buffer.mData {
                        memset(data, 0, Int(buffer.mDataByteSize))
                    }
                }
                isSilence.pointee = true
                return
            }

            isSilence.pointee = false

            let leftPtr = buffers[0].mData?.assumingMemoryBound(to: Float.self)
            let rightPtr: UnsafeMutablePointer<Float>? = buffers.count > 1
                ? buffers[1].mData?.assumingMemoryBound(to: Float.self)
                : nil
            let isInterleavedStereo = (buffers.count == 1 && buffers[0].mNumberChannels >= 2)

            let fadeStep = Float(invSampleRate / 0.040)
            let targetFade: Float = targetActive ? 1.0 : 0.0
            let twoPi = Double.pi * 2.0
            let capacityMask = Self.delayCapacity - 1

            for frame in 0..<frameCount {
                if targetActive {
                    while nextEventIndex < eventCount && eventsBase[nextEventIndex].timeSeconds <= playheadSeconds {
                        triggerVoice(event: eventsBase[nextEventIndex])
                        nextEventIndex += 1
                    }
                    playheadSeconds += invSampleRate
                    if playheadSeconds >= loopDurationSeconds {
                        playheadSeconds -= loopDurationSeconds
                        nextEventIndex = 0
                    }
                }

                if fadeGain < targetFade {
                    fadeGain = min(targetFade, fadeGain + fadeStep)
                } else if fadeGain > targetFade {
                    fadeGain = max(targetFade, fadeGain - fadeStep)
                }

                var dryLeft: Float = 0.0
                var dryRight: Float = 0.0

                for index in 0..<Self.maxVoices {
                    if !voicesBase[index].active { continue }

                    var voice = voicesBase[index]
                    let s1 = Float(sin(voice.phase))
                    let c1 = Float(cos(voice.phase))
                    let s2 = 2.0 * s1 * c1
                    let c2 = c1 * c1 - s1 * s1
                    let s3 = s2 * c1 + c2 * s1
                    let c3 = c2 * c1 - s2 * s1
                    let s5 = s3 * c2 + c3 * s2
                    let pluckTerm = (s5 * c2) * voice.envPluck * 0.032

                    let harmonicSum =
                        s1 * voice.env1 * 1.000 +
                        s2 * voice.env2 * 0.340 +
                        s3 * voice.env3 * 0.145 +
                        s5 * voice.env5 * 0.052 +
                        pluckTerm

                    let attackCurve = voice.attackProgress * (2.0 - voice.attackProgress)
                    let sample = harmonicSum * attackCurve * voice.amplitude * 0.56

                    dryLeft += sample * voice.gainLeft
                    dryRight += sample * voice.gainRight

                    voice.phase += voice.phaseIncrement
                    if voice.phase >= twoPi {
                        voice.phase -= twoPi
                    }
                    if voice.attackProgress < 1.0 {
                        voice.attackProgress = min(1.0, voice.attackProgress + voice.attackStep)
                    }

                    voice.env1 *= voice.decay1
                    voice.env2 *= voice.decay2
                    voice.env3 *= voice.decay3
                    voice.env5 *= voice.decay5
                    voice.envPluck *= voice.decayPluck

                    if voice.env1 < 1e-4 {
                        voice.active = false
                    }
                    voicesBase[index] = voice
                }

                // Gentle cross-coupled stereo parlor delay echo
                let readLeftIdx = (delayWriteIndex - delayTapLeftSamples) & capacityMask
                let readRightIdx = (delayWriteIndex - delayTapRightSamples) & capacityMask
                let delayedLeft = delayLeftBase[readLeftIdx]
                let delayedRight = delayRightBase[readRightIdx]

                feedbackLowpassLeft += lowpassCoeff * (delayedRight - feedbackLowpassLeft)
                feedbackLowpassRight += lowpassCoeff * (delayedLeft - feedbackLowpassRight)

                delayLeftBase[delayWriteIndex] = dryLeft + feedbackLowpassLeft * 0.25
                delayRightBase[delayWriteIndex] = dryRight + feedbackLowpassRight * 0.25
                delayWriteIndex = (delayWriteIndex + 1) & capacityMask

                let mixedLeft = (dryLeft + delayedLeft * 0.24) * Self.masterVolume * fadeGain
                let mixedRight = (dryRight + delayedRight * 0.24) * Self.masterVolume * fadeGain

                // Soft saturation ceiling so overlapping ringing voices stay silky and clip-free
                let outLeft = tanh(mixedLeft)
                let outRight = tanh(mixedRight)

                if let rightPtr, let leftPtr {
                    leftPtr[frame] = outLeft
                    rightPtr[frame] = outRight
                } else if let leftPtr {
                    if isInterleavedStereo {
                        leftPtr[frame * 2] = outLeft
                        leftPtr[frame * 2 + 1] = outRight
                    } else {
                        leftPtr[frame] = 0.5 * (outLeft + outRight)
                    }
                }
            }
        }
    }

    private struct ControlState: @unchecked Sendable {
        var isPlaying: Bool = false
        var stopGeneration: UInt64 = 0
        var engine: AVAudioEngine? = nil
        var sourceNode: AVAudioSourceNode? = nil
        var renderState: RenderState? = nil
        var configObserver: NSObjectProtocol? = nil
    }

    private let controlLock = OSAllocatedUnfairLock(initialState: ControlState())
    private let pauseQueue = DispatchQueue(label: "com.holotree.audio.control", qos: .userInitiated)
    private let compiledEvents: [NoteEvent]
    private let loopDurationSeconds: Double

    public var isPlaying: Bool {
        controlLock.withLock { $0.isPlaying }
    }

    public init() {
        let score = Self.buildChristmasScore()
        self.compiledEvents = score.events
        self.loopDurationSeconds = score.durationSeconds
    }

    deinit {
        controlLock.withLock { state in
            if let observer = state.configObserver {
                NotificationCenter.default.removeObserver(observer)
                state.configObserver = nil
            }
            state.renderState?.isEnabledAtomic.store(false, ordering: .relaxed)
            state.engine?.stop()
            state.isPlaying = false
        }
    }

    public func setEnabled(_ enabled: Bool) {
        if enabled {
            start()
        } else {
            stop()
        }
    }

    public func start() {
        controlLock.withLock { state in
            state.stopGeneration &+= 1
            if state.isPlaying, let engine = state.engine, engine.isRunning {
                state.renderState?.isEnabledAtomic.store(true, ordering: .relaxed)
                return
            }

            Self.configureAudioSessionSafely()

            if state.engine == nil || state.renderState == nil {
                guard let built = Self.buildEngine(
                    events: compiledEvents,
                    loopDurationSeconds: loopDurationSeconds
                ) else {
                    state.isPlaying = false
                    return
                }
                state.engine = built.engine
                state.sourceNode = built.sourceNode
                state.renderState = built.renderState
                installConfigurationObserverLocked(state: &state, engine: built.engine)
            }

            guard let engine = state.engine, let renderState = state.renderState else {
                state.isPlaying = false
                return
            }

            renderState.resetRequestedAtomic.store(true, ordering: .relaxed)
            renderState.isEnabledAtomic.store(true, ordering: .relaxed)

            do {
                if !engine.isRunning {
                    engine.prepare()
                    try engine.start()
                }
                state.isPlaying = true
            } catch {
                // Attempt one clean rebuild if the audio route changed since last run
                engine.stop()
                if let rebuilt = Self.buildEngine(
                    events: compiledEvents,
                    loopDurationSeconds: loopDurationSeconds
                ) {
                    rebuilt.renderState.resetRequestedAtomic.store(true, ordering: .relaxed)
                    rebuilt.renderState.isEnabledAtomic.store(true, ordering: .relaxed)
                    do {
                        rebuilt.engine.prepare()
                        try rebuilt.engine.start()
                        state.engine = rebuilt.engine
                        state.sourceNode = rebuilt.sourceNode
                        state.renderState = rebuilt.renderState
                        installConfigurationObserverLocked(state: &state, engine: rebuilt.engine)
                        state.isPlaying = true
                        return
                    } catch {
                        rebuilt.renderState.isEnabledAtomic.store(false, ordering: .relaxed)
                    }
                }
                renderState.isEnabledAtomic.store(false, ordering: .relaxed)
                state.isPlaying = false
            }
        }
    }

    public func stop() {
        let scheduledGeneration: UInt64? = controlLock.withLock { state in
            state.stopGeneration &+= 1
            let gen = state.stopGeneration
            state.renderState?.isEnabledAtomic.store(false, ordering: .relaxed)
            state.isPlaying = false
            return (state.engine?.isRunning == true) ? gen : nil
        }
        guard let gen = scheduledGeneration else { return }
        // Allow the 40 ms lock-free fade-out inside the audio render callback to complete
        // cleanly before pausing AVAudioEngine so stop never clicks.
        pauseQueue.asyncAfter(deadline: .now() + .milliseconds(60)) { [weak self] in
            guard let self else { return }
            self.controlLock.withLock { state in
                guard state.stopGeneration == gen, !state.isPlaying else { return }
                if let engine = state.engine, engine.isRunning {
                    engine.pause()
                }
            }
        }
    }

    private func installConfigurationObserverLocked(state: inout ControlState, engine: AVAudioEngine) {
        if let existing = state.configObserver {
            NotificationCenter.default.removeObserver(existing)
            state.configObserver = nil
        }
        state.configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.pauseQueue.async { [weak self] in
                guard let self else { return }
                let shouldRestart = self.controlLock.withLock { state in
                    if state.isPlaying {
                        state.engine?.stop()
                        state.engine = nil
                        state.sourceNode = nil
                        state.renderState = nil
                        return true
                    }
                    return false
                }
                if shouldRestart {
                    self.start()
                }
            }
        }
    }

    // MARK: - Audio Engine Construction & Session Setup

    private static func configureAudioSessionSafely() {
        #if os(iOS)
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
            try session.setActive(true, options: [])
        } catch {
            // Silently degrade in LiveContainer / restricted audio environments.
        }
        #endif
    }

    private static func buildEngine(
        events: [NoteEvent],
        loopDurationSeconds: Double
    ) -> (engine: AVAudioEngine, sourceNode: AVAudioSourceNode, renderState: RenderState)? {
        let engine = AVAudioEngine()
        let mainMixer = engine.mainMixerNode
        let outputFormat = engine.outputNode.outputFormat(forBus: 0)
        let hardwareRate = outputFormat.sampleRate
        let sampleRate = (hardwareRate.isFinite && hardwareRate >= 8_000.0 && hardwareRate <= 192_000.0)
            ? hardwareRate
            : 44_100.0

        guard let renderFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else {
            return nil
        }

        let renderState = RenderState(
            sampleRate: sampleRate,
            events: events,
            loopDurationSeconds: loopDurationSeconds
        )

        let sourceNode = AVAudioSourceNode(format: renderFormat) { isSilence, _, frameCount, audioBufferList -> OSStatus in
            renderState.render(
                isSilence: isSilence,
                frameCount: Int(frameCount),
                audioBufferList: audioBufferList
            )
            return noErr
        }

        engine.attach(sourceNode)
        engine.connect(sourceNode, to: mainMixer, format: renderFormat)
        mainMixer.outputVolume = 1.0
        return (engine, sourceNode, renderState)
    }

    // MARK: - Christmas Music Box Arrangement
    // Loops: (1) Silent Night (平安夜, C Major, 3/4) -> (2) We Wish You a Merry Christmas (G Major, 3/4)

    private static func buildChristmasScore() -> (events: [NoteEvent], durationSeconds: Double) {
        var events: [NoteEvent] = []
        events.reserveCapacity(320)

        func addNote(at time: Double, midi: UInt8, velocity: Float, panOffset: Float = 0.0) {
            let naturalPan = Float(min(max((Double(midi) - 70.0) / 30.0, -0.35), 0.35))
            let pan = min(max(naturalPan + panOffset, -0.65), 0.65)
            events.append(NoteEvent(timeSeconds: time, midiNote: midi, velocity: velocity, pan: pan))
        }

        func addWaltzBar(start: Double, beat: Double, bass: UInt8, mid: UInt8, high: UInt8, vel: Float = 0.38) {
            addNote(at: start, midi: bass, velocity: vel * 1.08, panOffset: -0.14)
            addNote(at: start + beat, midi: mid, velocity: vel * 0.88, panOffset: 0.04)
            addNote(at: start + beat * 2.0, midi: high, velocity: vel * 0.82, panOffset: 0.14)
        }

        var cursor: Double = 0.35

        // ============================================================
        // 1. Silent Night (平安夜) — C Major, 3/4 waltz, tender 82 BPM
        // ============================================================
        do {
            let beat = 60.0 / 82.0
            let start = cursor

            // Melody: (midiNote, durationInBeats, velocity)
            let melody: [(UInt8, Double, Float)] = [
                // Bars 1–2: "Silent night"
                (79, 1.5, 0.92), (81, 0.5, 0.84), (79, 1.0, 0.88),
                (76, 3.0, 0.90),
                // Bars 3–4: "Holy night"
                (79, 1.5, 0.90), (81, 0.5, 0.84), (79, 1.0, 0.88),
                (76, 3.0, 0.88),
                // Bars 5–6: "All is calm"
                (86, 2.0, 0.95), (86, 1.0, 0.86),
                (83, 3.0, 0.90),
                // Bars 7–8: "All is bright"
                (84, 2.0, 0.94), (84, 1.0, 0.86),
                (79, 3.0, 0.88),
                // Bars 9–10: "Round yon Virgin"
                (81, 2.0, 0.92), (81, 1.0, 0.85),
                (84, 1.5, 0.94), (83, 0.5, 0.86), (81, 1.0, 0.86),
                // Bars 11–12: "Mother and Child"
                (79, 1.5, 0.90), (81, 0.5, 0.84), (79, 1.0, 0.86),
                (76, 3.0, 0.88),
                // Bars 13–14: "Holy Infant so"
                (81, 2.0, 0.92), (81, 1.0, 0.85),
                (84, 1.5, 0.94), (83, 0.5, 0.86), (81, 1.0, 0.86),
                // Bars 15–16: "tender and mild"
                (79, 1.5, 0.90), (81, 0.5, 0.84), (79, 1.0, 0.86),
                (76, 3.0, 0.88),
                // Bars 17–18: "Sleep in heavenly"
                (86, 2.0, 0.98), (86, 1.0, 0.90),
                (89, 1.5, 0.96), (86, 0.5, 0.88), (83, 1.0, 0.86),
                // Bars 19–20: "peace"
                (84, 3.0, 0.95),
                (88, 3.0, 0.92),
                // Bars 21–22: "Sleep in heavenly"
                (84, 1.0, 0.88), (79, 1.0, 0.84), (76, 1.0, 0.82),
                (79, 1.5, 0.86), (77, 0.5, 0.80), (74, 1.0, 0.78),
                // Bars 23–24: "peace"
                (72, 6.0, 0.86)
            ]

            var melodyTime = start
            for (midi, beats, vel) in melody {
                addNote(at: melodyTime, midi: midi, velocity: vel, panOffset: 0.08)
                melodyTime += beats * beat
            }

            // Delicate music-box waltz accompaniment across the 24 bars
            let chords: [(UInt8, UInt8, UInt8)] = [
                (60, 67, 72), (60, 67, 72), // C
                (60, 67, 72), (60, 67, 72), // C
                (55, 62, 67), (55, 65, 71), // G -> G7
                (60, 67, 72), (60, 64, 72), // C
                (65, 69, 72), (65, 69, 72), // F
                (60, 67, 72), (60, 64, 72), // C
                (65, 69, 72), (65, 69, 72), // F
                (60, 67, 72), (60, 64, 72), // C
                (55, 62, 67), (55, 65, 71), // G -> G7
                (60, 67, 72), (60, 67, 76), // C
                (55, 64, 72), (55, 62, 71), // C/G -> G7
                (60, 67, 72)                // C
            ]

            for (barIndex, chord) in chords.enumerated() {
                let barStart = start + Double(barIndex) * 3.0 * beat
                addWaltzBar(start: barStart, beat: beat, bass: chord.0, mid: chord.1, high: chord.2, vel: 0.36)
            }

            // Gentle sparkling final C major arpeggio in bar 24
            let arpStart = start + 23.0 * 3.0 * beat
            addNote(at: arpStart, midi: 60, velocity: 0.42, panOffset: -0.15)
            addNote(at: arpStart + beat * 0.45, midi: 67, velocity: 0.40, panOffset: -0.05)
            addNote(at: arpStart + beat * 0.90, midi: 72, velocity: 0.42, panOffset: 0.05)
            addNote(at: arpStart + beat * 1.35, midi: 76, velocity: 0.45, panOffset: 0.14)
            addNote(at: arpStart + beat * 1.80, midi: 84, velocity: 0.50, panOffset: 0.22)

            cursor = start + 24.0 * 3.0 * beat + 1.85
        }

        // ============================================================
        // 2. We Wish You a Merry Christmas — G Major, 3/4, warm 122 BPM
        // ============================================================
        do {
            let beat = 60.0 / 122.0
            let pickupStart = cursor
            let downbeatStart = pickupStart + beat

            let melody: [(UInt8, Double, Float)] = [
                // Pickup: "We"
                (74, 1.0, 0.84),
                // Bar 1: "wish you a Mer-ry"
                (79, 1.0, 0.94), (79, 0.5, 0.84), (81, 0.5, 0.86), (79, 0.5, 0.84), (78, 0.5, 0.82),
                // Bar 2: "Christ-mas, We"
                (76, 1.0, 0.90), (76, 1.0, 0.84), (76, 1.0, 0.86),
                // Bar 3: "wish you a Mer-ry"
                (81, 1.0, 0.94), (81, 0.5, 0.84), (83, 0.5, 0.88), (81, 0.5, 0.84), (79, 0.5, 0.82),
                // Bar 4: "Christ-mas, We"
                (78, 1.0, 0.90), (74, 1.0, 0.84), (74, 1.0, 0.86),
                // Bar 5: "wish you a Mer-ry"
                (83, 1.0, 0.96), (83, 0.5, 0.86), (84, 0.5, 0.90), (83, 0.5, 0.86), (81, 0.5, 0.84),
                // Bar 6: "Christ-mas and a"
                (79, 1.0, 0.92), (76, 1.0, 0.86), (74, 0.5, 0.82), (74, 0.5, 0.82),
                // Bar 7: "Hap-py New"
                (76, 1.0, 0.90), (81, 1.0, 0.94), (78, 1.0, 0.90),
                // Bar 8: "Year! Good"
                (79, 2.0, 0.96), (74, 1.0, 0.84),
                // Bar 9: "ti-dings we"
                (79, 1.0, 0.92), (79, 1.0, 0.86), (79, 1.0, 0.86),
                // Bar 10: "bring to"
                (78, 2.0, 0.90), (78, 1.0, 0.84),
                // Bar 11: "you and your"
                (79, 1.0, 0.92), (78, 1.0, 0.86), (76, 1.0, 0.84),
                // Bar 12: "kin; Good"
                (74, 2.0, 0.88), (81, 1.0, 0.90),
                // Bar 13: "ti-dings for"
                (83, 1.0, 0.96), (81, 1.0, 0.90), (79, 1.0, 0.88),
                // Bar 14: "Christ-mas and a"
                (86, 1.0, 0.96), (74, 1.0, 0.84), (74, 0.5, 0.82), (74, 0.5, 0.82),
                // Bar 15: "Hap-py New"
                (76, 1.0, 0.90), (81, 1.0, 0.94), (78, 1.0, 0.90),
                // Bar 16: "Year!"
                (79, 3.0, 0.96)
            ]

            var melodyTime = pickupStart
            for (midi, beats, vel) in melody {
                addNote(at: melodyTime, midi: midi, velocity: vel, panOffset: 0.06)
                melodyTime += beats * beat
            }

            // 16 bars of cheerful music-box waltz harmony
            let chords: [(UInt8, UInt8, UInt8)] = [
                (55, 62, 71), // Bar 1: G
                (60, 67, 72), // Bar 2: C
                (57, 64, 72), // Bar 3: Am7
                (62, 66, 69), // Bar 4: D
                (59, 66, 71), // Bar 5: B/Bm
                (64, 67, 71), // Bar 6: Em
                (60, 69, 74), // Bar 7: C - D7
                (55, 62, 71), // Bar 8: G
                (55, 62, 71), // Bar 9: G
                (62, 66, 69), // Bar 10: D
                (64, 67, 71), // Bar 11: Em
                (62, 66, 69), // Bar 12: D
                (55, 62, 71), // Bar 13: G
                (59, 62, 67), // Bar 14: G/B - D
                (60, 69, 74), // Bar 15: C - D7
                (55, 62, 71)  // Bar 16: G
            ]

            for (barIndex, chord) in chords.enumerated() {
                let barStart = downbeatStart + Double(barIndex) * 3.0 * beat
                addWaltzBar(start: barStart, beat: beat, bass: chord.0, mid: chord.1, high: chord.2, vel: 0.38)
            }

            // Sparkling final G major flourish
            let endArp = downbeatStart + 15.0 * 3.0 * beat + beat * 0.75
            addNote(at: endArp, midi: 71, velocity: 0.44, panOffset: -0.05)
            addNote(at: endArp + beat * 0.35, midi: 74, velocity: 0.46, panOffset: 0.05)
            addNote(at: endArp + beat * 0.70, midi: 79, velocity: 0.48, panOffset: 0.14)
            addNote(at: endArp + beat * 1.05, midi: 83, velocity: 0.50, panOffset: 0.22)
            addNote(at: endArp + beat * 1.40, midi: 91, velocity: 0.54, panOffset: 0.28)

            cursor = downbeatStart + 16.0 * 3.0 * beat + 2.25
        }

        events.sort { lhs, rhs in
            if lhs.timeSeconds == rhs.timeSeconds {
                return lhs.midiNote < rhs.midiNote
            }
            return lhs.timeSeconds < rhs.timeSeconds
        }

        return (events, cursor)
    }
}
