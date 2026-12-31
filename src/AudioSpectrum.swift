// Live system audio spectrum analyzer using CoreAudio Process Taps (macOS 14.2+) + Accelerate vDSP FFT.
// Runs ONLY while music is actively playing so idle CPU stays ~0%.
// Computes 5 musical log-spaced frequency bands (Sub-Bass, Bass, Low-Mid, Presence, Treble)
// with fast punchy attack and smooth decay so the notch visualizer reacts directly to the bass & beat.

import Accelerate
import AppKit
import AudioToolbox
import CoreAudio
import Observation
import SwiftUI

extension P {
    static var liveAudioSpectrum: Bool { bool("liveAudioSpectrum", true) }
}

@MainActor @Observable
final class AudioSpectrum {
    static let shared = AudioSpectrum()

    /// 5 live normalized bar heights (0.14...1.0): [sub-bass, bass, low-mid, upper-mid, treble].
    var bars: [CGFloat] = [0.22, 0.22, 0.22, 0.22, 0.22]
    /// True once real non-silent audio frames are flowing from the CoreAudio Process Tap.
    var hasLiveSignal = false
    /// Human-readable status for Settings › Now Playing.
    var status = "Idle"

    @ObservationIgnored private let engine = SpectrumTapEngine()
    @ObservationIgnored private var running = false
    @ObservationIgnored private var decayTimer: Timer?

    private init() {
        engine.onBands = { [weak self] values, live in
            Task { @MainActor [weak self] in
                guard let self, self.running else { return }
                self.hasLiveSignal = live
                self.bars = values
                if live && self.status != "Live audio connected" {
                    self.status = "Live audio connected"
                }
            }
        }
        engine.onStatus = { [weak self] text in
            Task { @MainActor [weak self] in
                self?.status = text
            }
        }
    }

    func sync(playing: Bool) {
        let want = playing && P.liveAudioSpectrum && P.bool("showMediaVisualizer", true) && !LockCards.isLocked
        if want && !running {
            start()
        } else if !want && running {
            stop()
        }
    }

    func start() {
        guard !running else { return }
        guard #available(macOS 14.2, *) else {
            status = "Requires macOS 14.2+"
            return
        }
        running = true
        status = "Connecting to system audio…"
        engine.start()
        // Smooth decay to rest if playback goes briefly silent between tracks.
        let t = Timer(timeInterval: 1.0 / 20.0, repeats: true) { _ in
            MainActor.assumeIsolated { AudioSpectrum.shared.tickDecay() }
        }
        RunLoop.main.add(t, forMode: .common)
        decayTimer = t
    }

    func stop() {
        guard running else { return }
        running = false
        decayTimer?.invalidate()
        decayTimer = nil
        engine.stop()
        hasLiveSignal = false
        bars = [0.22, 0.22, 0.22, 0.22, 0.22]
        status = "Idle"
    }

    private func tickDecay() {
        guard running, engine.secondsSinceAudio > 0.25 else { return }
        var next = bars
        var changed = false
        for i in 0..<next.count {
            let v = max(0.16, next[i] * 0.84)
            if abs(v - next[i]) > 0.005 { next[i] = v; changed = true }
        }
        if changed { bars = next }
    }

    func openSystemAudioSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture") {
            NSWorkspace.shared.open(url)
        } else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}

// MARK: - CoreAudio Process Tap + vDSP FFT Engine (runs off main thread)

private final class SpectrumTapEngine: @unchecked Sendable {
    var onBands: (([CGFloat], Bool) -> Void)?
    var onStatus: ((String) -> Void)?

    private let queue = DispatchQueue(label: "notchflow.spectrum", qos: .userInteractive)
    private var tapID: AudioObjectID = kAudioObjectUnknown
    private var aggregateID: AudioObjectID = kAudioObjectUnknown
    private var ioProcID: AudioDeviceIOProcID?
    private var active = false

    // FFT scratch space (512-point real FFT, pre-allocated — zero allocations in audio callback)
    private static let fftSize = 512
    private static let log2n = vDSP_Length(9)
    private static let halfN = fftSize / 2
    private var fftSetup: FFTSetup?
    private var window = [Float](repeating: 0, count: fftSize)
    private var ring = [Float](repeating: 0, count: fftSize)
    private var ringWrite = 0
    private var windowed = [Float](repeating: 0, count: fftSize)
    private var realBuf = [Float](repeating: 0, count: halfN)
    private var imagBuf = [Float](repeating: 0, count: halfN)
    private var mags = [Float](repeating: 0, count: halfN)
    private var amps = [Float](repeating: 0, count: halfN)

    private var smoothed: [Float] = [0.2, 0.2, 0.2, 0.2, 0.2]
    private var peakEnvelope: Float = 0.08
    private var sampleRate: Double = 48_000
    private var lastPublish: Double = 0
    private var lastAudioStamp: Double = 0
    private var liveFramesCount = 0

    var secondsSinceAudio: Double {
        let now = CACurrentMediaTime()
        return lastAudioStamp > 0 ? max(0, now - lastAudioStamp) : 99
    }

    init() {
        fftSetup = vDSP_create_fftsetup(Self.log2n, FFTRadix(kFFTRadix2))
        vDSP_hann_window(&window, vDSP_Length(Self.fftSize), Int32(vDSP_HANN_NORM))
    }

    deinit {
        stopSync()
        if let setup = fftSetup { vDSP_destroy_fftsetup(setup) }
    }

    func start() {
        queue.async { [weak self] in
            self?.startSync()
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.stopSync()
        }
    }

    private func startSync() {
        guard !active else { return }
        guard #available(macOS 14.2, *) else { return }
        stopSync()

        let desc = CATapDescription(monoGlobalTapButExcludeProcesses: [])
        desc.name = "NotchFlow Visualizer Tap"
        desc.isPrivate = true
        desc.muteBehavior = .unmuted

        var newTapID = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(desc, &newTapID)
        guard tapStatus == noErr, newTapID != kAudioObjectUnknown else {
            onStatus?("Allow System Audio Recording in Privacy & Security")
            return
        }
        tapID = newTapID

        // Read actual tap sample rate if available.
        var asbd = AudioStreamBasicDescription()
        var asbdSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var fmtAddr = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectGetPropertyData(newTapID, &fmtAddr, 0, nil, &asbdSize, &asbd) == noErr, asbd.mSampleRate > 8000 {
            sampleRate = asbd.mSampleRate
        } else {
            sampleRate = 48_000
        }

        let tapUID = desc.uuid.uuidString
        let aggUID = "app.notchflow.mac.spectrum.\(UUID().uuidString)"
        let aggDesc: [String: Any] = [
            kAudioAggregateDeviceNameKey as String: "NotchFlow Spectrum Tap",
            kAudioAggregateDeviceUIDKey as String: aggUID,
            kAudioAggregateDeviceIsPrivateKey as String: true,
            kAudioAggregateDeviceIsStackedKey as String: false,
            kAudioAggregateDeviceTapAutoStartKey as String: true,
            kAudioAggregateDeviceTapListKey as String: [
                [
                    kAudioSubTapUIDKey as String: tapUID,
                    kAudioSubTapDriftCompensationKey as String: true,
                ]
            ],
        ]

        var newAggID = AudioObjectID(kAudioObjectUnknown)
        let aggStatus = AudioHardwareCreateAggregateDevice(aggDesc as CFDictionary, &newAggID)
        guard aggStatus == noErr, newAggID != kAudioObjectUnknown else {
            AudioHardwareDestroyProcessTap(newTapID)
            tapID = kAudioObjectUnknown
            onStatus?("Audio tap unavailable (status \(aggStatus))")
            return
        }
        aggregateID = newAggID

        var procID: AudioDeviceIOProcID?
        let ioStatus = AudioDeviceCreateIOProcIDWithBlock(&procID, newAggID, queue) { [weak self] _, inInputData, _, _, _ in
            self?.processAudio(inInputData)
        }
        guard ioStatus == noErr, let procID else {
            stopSync()
            onStatus?("Couldn't start audio analyzer")
            return
        }
        ioProcID = procID

        let startStatus = AudioDeviceStart(newAggID, procID)
        guard startStatus == noErr else {
            stopSync()
            onStatus?("Allow System Audio Recording in Privacy & Security")
            return
        }

        active = true
        liveFramesCount = 0
        peakEnvelope = 0.08
        smoothed = [0.2, 0.2, 0.2, 0.2, 0.2]
    }

    private func stopSync() {
        active = false
        if aggregateID != kAudioObjectUnknown {
            if let procID = ioProcID {
                _ = AudioDeviceStop(aggregateID, procID)
                _ = AudioDeviceDestroyIOProcID(aggregateID, procID)
                ioProcID = nil
            }
            _ = AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = kAudioObjectUnknown
        }
        if tapID != kAudioObjectUnknown {
            if #available(macOS 14.2, *) {
                _ = AudioHardwareDestroyProcessTap(tapID)
            }
            tapID = kAudioObjectUnknown
        }
    }

    private func processAudio(_ bufferListPtr: UnsafePointer<AudioBufferList>) {
        guard active else { return }
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: bufferListPtr))
        guard let first = list.first, let mData = first.mData, first.mDataByteSize >= 4 else { return }

        let channels = max(1, Int(first.mNumberChannels))
        let totalFloats = Int(first.mDataByteSize) / MemoryLayout<Float>.size
        let frameCount = totalFloats / channels
        guard frameCount > 0 else { return }

        let samples = mData.assumingMemoryBound(to: Float.self)
        var peakAbs: Float = 0
        for f in 0..<frameCount {
            var s = samples[f * channels]
            if channels > 1 {
                s = 0.5 * (s + samples[f * channels + 1])
            }
            let a = abs(s)
            if a > peakAbs { peakAbs = a }
            ring[ringWrite] = s
            ringWrite = (ringWrite + 1) % Self.fftSize
        }

        let now = CACurrentMediaTime()
        if peakAbs > 0.0004 {
            lastAudioStamp = now
            liveFramesCount = min(liveFramesCount + 1, 100)
        }
        // Throttle FFT & UI updates to ~30 Hz (low CPU, silky smooth bar motion).
        guard now - lastPublish >= 0.033 else { return }
        lastPublish = now

        let live = liveFramesCount >= 3
        guard live else { return }

        computeSpectrumAndPublish()
    }

    private func computeSpectrumAndPublish() {
        guard let fftSetup else { return }
        let n = Self.fftSize
        let half = Self.halfN

        // Unwrap circular ring buffer in chronological order and apply Hann window.
        let tail = n - ringWrite
        for i in 0..<tail { windowed[i] = ring[ringWrite + i] * window[i] }
        for i in 0..<ringWrite { windowed[tail + i] = ring[i] * window[tail + i] }

        // Pack real samples into split complex even/odd arrays and execute real FFT.
        realBuf.withUnsafeMutableBufferPointer { rPtr in
            imagBuf.withUnsafeMutableBufferPointer { iPtr in
                var split = DSPSplitComplex(realp: rPtr.baseAddress!, imagp: iPtr.baseAddress!)
                windowed.withUnsafeBufferPointer { wPtr in
                    wPtr.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { cPtr in
                        vDSP_ctoz(cPtr, 2, &split, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(fftSetup, &split, 1, Self.log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &mags, 1, vDSP_Length(half))
            }
        }

        // Convert squared magnitudes to amplitude magnitudes.
        var count = Int32(half)
        vvsqrtf(&amps, &mags, &count)

        let binHz = Float(sampleRate) / Float(n)
        // 5 punchy musical bands: Sub-Bass (40-140Hz), Bass (140-340Hz), Low-Mid (340-950Hz), Presence (950-2800Hz), Treble (2800-9500Hz)
        let ranges: [(Float, Float, Float)] = [
            (35, 145, 1.35),     // Sub-bass / kick boost
            (145, 360, 1.15),    // Bass / punch
            (360, 980, 1.05),    // Vocals / low-mid
            (980, 2800, 1.25),   // Upper-mid / snare crack
            (2800, 9500, 1.55),  // Treble / hi-hat sparkle
        ]

        var raw: [Float] = [0, 0, 0, 0, 0]
        var frameMax: Float = 0
        for (idx, r) in ranges.enumerated() {
            let lo = max(1, min(half - 1, Int(floor(r.0 / binHz))))
            let hi = max(lo, min(half - 1, Int(ceil(r.1 / binHz))))
            var bandPeak: Float = 0
            var bandSum: Float = 0
            for b in lo...hi {
                let v = amps[b]
                if v > bandPeak { bandPeak = v }
                bandSum += v
            }
            let bandAvg = bandSum / Float(hi - lo + 1)
            // Blend peak + average so sharp kick drums and snares pop visibly.
            let val = (bandPeak * 0.65 + bandAvg * 0.35) * r.2
            raw[idx] = val
            if val > frameMax { frameMax = val }
        }

        // Dynamic auto-gain envelope: rises fast on loud hits, relaxes gently on quiet passages.
        if frameMax > peakEnvelope {
            peakEnvelope = peakEnvelope * 0.72 + frameMax * 0.28
        } else {
            peakEnvelope = max(0.06, peakEnvelope * 0.985)
        }

        var out = [CGFloat](repeating: 0.16, count: 5)
        for i in 0..<5 {
            let norm = min(1.0, max(0.0, raw[i] / max(0.05, peakEnvelope)))
            // Gamma curve lifts mid-hits while preserving bass punch contrast.
            let shaped = powf(norm, 0.78)
            let prev = smoothed[i]
            let next = shaped > prev ? (prev + (shaped - prev) * 0.64) : (prev + (shaped - prev) * 0.24)
            smoothed[i] = next
            out[i] = CGFloat(0.16 + next * 0.84)
        }

        onBands?(out, true)
    }
}
