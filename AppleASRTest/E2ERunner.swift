import Foundation
import AVFoundation
import UIKit
import Combine

@MainActor
final class E2ERunner: NSObject, ObservableObject, @preconcurrency AVSpeechSynthesizerDelegate {
    enum InputSource: Equatable { case microphone, files }
    @Published var running = false
    @Published var status = "未开始"
    @Published var transcript = ""
    @Published var translation = ""
    @Published var log = ""
    @Published var micMode = "measurement"
    @Published var silenceMs = 1000
    @Published var relayURL = "http://192.168.0.4:8766/tr"
    @Published var ttsEnabled = true
    @Published var rows: [Row] = []
    @Published var processing = false
    struct Row: Identifiable { let id: Int; let lang: String; let original: String; let translated: String; let segmentTime: String; let voiceTime: String; let error: String }

    private let engine = NanoEngine()
    private var audio = AVAudioEngine()
    private var playerNode = AVAudioPlayerNode()
    private var audioConfigurationObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    private var tapInstalled = false
    private var fileFeeder: Task<Void, Never>?
    private let speech = AVSpeechSynthesizer()
    private let pipeline = E2EAudioPipeline()
    private var audioContinuation: AsyncStream<[Float]>.Continuation?
    private var audioConsumer: Task<Void, Never>?
    private var modelLoadTask: Task<Void, Never>?
    private var consumedSamples: Int64 = 0
    private var inputSeconds = 0.0
    private let stateLock = NSLock()
    private var speaking = false
    private var acceptingAudio = false
    private var sessionStart = 0.0
    private var id = 0
    private var modeAtStart = "measurement"
    private var silenceAtStart = 600
    private var sessionName = ""
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?
    private var firstTapAudioSeen = false
    private var inputFrames: Int64 = 0
    private var outputSamples: Int64 = 0
    private var lastAudioReport = 0.0
    private var firstTapWall: TimeInterval?
    private var wallClockByAudioSample: [(Int64, TimeInterval)] = []
    private var voiceConverter: AVAudioConverter?
    private var pending: [Task<Void, Never>] = []
    private var startContinuation: CheckedContinuation<TimeInterval?, Never>?
    private var finishContinuation: CheckedContinuation<Bool, Never>?
    private var renderContinuation: CheckedContinuation<(TimeInterval, TimeInterval)?, Never>?
    private var renderID = 0
    private var renderStartTimeout: Task<Void, Never>?
    private var renderFinishTimeout: Task<Void, Never>?
    private var ttsBufferCount = 0
    private var ttsFrameCount: AVAudioFramePosition = 0
    private var ttsFirstSchedule: TimeInterval?
    private var activeSpeechID: ObjectIdentifier?
    private var speechStartTimeout: Task<Void, Never>?
    private var speechFinishTimeout: Task<Void, Never>?
    private var speechTimedOut = false
    private var lastPlayFailure: String?
    private var ttsFailureReason: String?
    private var engineRestarts = 0
    private var speechCallTime: TimeInterval = 0
    private var delayedUnpause: DispatchWorkItem?
    private var noiseReady = false
    private var modelReadyWaiters: [CheckedContinuation<Void, Never>] = []
    private var modelLoadFailed: String?
    private var renderHasAudio = false
    private var renderFinished = false
    @Published var speechTesting = false
    private var renderDone = false
    private var scheduledBuffers = 0
    private var playedBuffers = 0
    private let header = "id,wav,mic_mode,silence_ms,lang,asr_text,tr_text,seg_audio_s,queue_wait_s,asr_s,tr_first_s,tr_full_s,tts_start_s,e2e_text_s,e2e_first_char_s,e2e_voice_s,mem_mb,error,wall_end_s,audio_clock_s"
    private var csvURL: URL { docs.appendingPathComponent("e2e5_\(sessionName).csv") }
    private var zipURL: URL { docs.appendingPathComponent("e2e5_\(sessionName).zip") }
    private var outDir: URL { docs.appendingPathComponent("e2e5_\(sessionName)") }
    private var docs: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    private var audioMode: AVAudioSession.Mode { micMode == "voiceChat" ? .voiceChat : (micMode == "default" ? .default : .measurement) }
    private static let captureTargetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    private static let speechTargetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)!

    override init() {
        super.init(); speech.delegate = self
        registerAudioNotifications()
    }

    func start(_ source: InputSource) {
        guard !processing, !speechTesting else { return }
        guard !running else { return }
        sessionName = (source == .files ? "file_" : "") + Self.stamp(); modeAtStart = micMode; silenceAtStart = [600, 800, 1000].contains(silenceMs) ? silenceMs : 1000
        sessionStart = 0; firstTapWall = nil; firstTapAudioSeen = false; inputFrames = 0; inputSeconds = 0; outputSamples = 0; consumedSamples = 0; wallClockByAudioSample = []; lastAudioReport = ProcessInfo.processInfo.systemUptime; id = 0; rows = []; transcript = ""; translation = ""; log = ""; pending = []; noiseReady = false
        do { try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true) } catch { status = "结果目录创建失败：\(error.localizedDescription)"; return }
        modelReadyWaiters = []; modelLoadFailed = nil
        do { try Data((header + "\n").utf8).write(to: csvURL, options: .atomic) } catch { status = "CSV 创建失败：\(error.localizedDescription)"; return }
        UIApplication.shared.isIdleTimerDisabled = true
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: audioMode, options: [.defaultToSpeaker])
            try session.setActive(true)
            try session.overrideOutputAudioPort(.speaker)
        } catch { status = "音频会话失败：\(error.localizedDescription)"; UIApplication.shared.isIdleTimerDisabled = false; return }
        let route = session.currentRoute.outputs.map { "\($0.portType.rawValue):\($0.portName)" }.joined(separator: ",")
        log = "route=\(route) outputVolume=\(session.outputVolume) mode=\(modeAtStart)\n"
        stateLock.lock(); acceptingAudio = true; speaking = false; stateLock.unlock()
        makeEngine()
        let (stream, continuation) = AsyncStream.makeStream(of: [Float].self, bufferingPolicy: .unbounded)
        audioContinuation = continuation
        audioConsumer = Task { [weak self] in
            guard let self else { return }
            await self.pipeline.reset()
            for await samples in stream { await self.consume(samples) }
        }
        engineRestarts = 0
        if source == .microphone {
            guard installCaptureTap() else {
                removeTapIfInstalled()
                audio.stop()
                status = "无法创建 16kHz 音频转换器"
                acceptingAudio = false
                audioContinuation?.finish(); audioContinuation = nil
                UIApplication.shared.isIdleTimerDisabled = false
                return
            }
        }
        audio.prepare()
        do { try audio.start(); running = true; status = "收音中（\(modeAtStart)，静音\(silenceAtStart)ms）; 加载 NC 模型…" }
        catch { removeTapIfInstalled(); audio.stop(); status = "麦克风启动失败：\(error.localizedDescription)"; acceptingAudio = false; audioContinuation?.finish(); audioContinuation = nil; UIApplication.shared.isIdleTimerDisabled = false; return }
        if source == .files {
            log += "file_test_start\n"
            fileFeeder = Task { [weak self] in
                guard let self else { return }
                await self.feedRecordedFiles()
            }
        }
        modelLoadTask = Task { [weak self] in
            guard let self else { return }
            do { let loaded = try await self.engine.load(gpu: false); self.noiseReady = true; self.status = "收音中；NC 模型已加载（\(String(format: "%.2f", loaded.seconds))s）" }
            catch { self.modelLoadFailed = error.localizedDescription; self.noiseReady = true; self.status = "模型加载失败：\(error.localizedDescription)" }
            let waiters = self.modelReadyWaiters; self.modelReadyWaiters.removeAll()
            for waiter in waiters { waiter.resume() }
        }
    }

    func speechTest() {
        guard !running, !processing, !speechTesting else { return }
        speechTesting = true
        engineRestarts = 0
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: audioMode, options: [.defaultToSpeaker])
            try session.setActive(true)
            try session.overrideOutputAudioPort(.speaker)
            makeEngine()
            guard installSpeechTestTap() else {
                throw NSError(domain: "AppleASRTest.Audio", code: 1)
            }
            audio.prepare(); try audio.start()
        } catch { removeTapIfInstalled(); audio.stop(); playerNode.stop(); speechTesting = false; status = "朗读测试启动失败：\(error.localizedDescription)"; return }
        status = "朗读测试中（\(micMode)）"
        let selectedMode = micMode
        Task { [weak self] in
            guard let self else { return }
            if let zh = AVSpeechSynthesisVoice(language: "zh-CN") { _ = await self.speak("你好，这是朗读测试。", voice: zh) }
            if let en = AVSpeechSynthesisVoice(language: "en-US") { _ = await self.speak("Hello, this is a speech test.", voice: en) }
            await MainActor.run {
                self.playerNode.stop()
                self.removeTapIfInstalled()
                self.audio.stop()
                self.speechTesting = false; self.status = "朗读测试完成（\(selectedMode)）"; self.log += "speech_test_complete\n"
            }
        }
    }
    func stop() {
        guard running else { return }
        fileFeeder?.cancel(); fileFeeder = nil
        processing = true
        running = false
        stateLock.lock(); acceptingAudio = false; stateLock.unlock()
        removeTapIfInstalled()
        Self.conversionQueue.sync {
            if let tail = self.convertTo16k(eos: true), !tail.isEmpty {
                self.outputSamples += Int64(tail.count)
                self.audioContinuation?.yield(tail)
            }
            self.converter = nil
            self.inputFormat = nil
        }
        UIApplication.shared.isIdleTimerDisabled = false
        audioContinuation?.finish(); audioContinuation = nil
        status = "停止收音，处理队列…"
        Task { [weak self] in
            guard let self else { return }
            await self.audioConsumer?.value
            self.audioConsumer = nil
            let segments = await self.pipeline.finishPending()
            for segment in segments { await self.enqueue(segment) }
            for task in self.pending { await task.value }
            await self.modelLoadTask?.value
            self.modelLoadTask = nil
            await self.engine.unload()
            await MainActor.run { self.makeZip(); self.playerNode.stop(); self.audio.stop(); self.processing = false; self.status = "已停止；可上传 CSV 和 WAV ZIP" }
        }
    }

    private func consume(_ samples: [Float]) async {
        let segments = await pipeline.ingest(samples, silenceMs: silenceAtStart)
        for segment in segments { await enqueue(segment) }
        Self.conversionQueue.sync { consumedSamples += Int64(samples.count) }
    }

    private func enqueue(_ segment: E2ESegment) async {
        id += 1
        let number = id
        guard !segment.tooShort else {
            appendRow(["\(number)", "", modeAtStart, "\(silenceAtStart)", "", "", "", fmt(segment.samples), "", "", "", "", "", "", "", "", "", "too_short", "", ""])
            return
        }
        let wav = outDir.appendingPathComponent("\(number).wav")
        do { try writeWav(segment.samples, to: wav) }
        catch { appendRow(["\(number)", wav.lastPathComponent, modeAtStart, "\(silenceAtStart)", "", "", "", fmt(segment.samples), "", "", "", "", "", "", "", "", "", "wav_write: \(error.localizedDescription)", "", ""]); return }
        let queuedAt = ProcessInfo.processInfo.systemUptime
        let predecessor = pending.last
        let task = Task { [weak self] in
            await predecessor?.value
            await self?.process(number: number, segment: segment, wav: wav, queuedAt: queuedAt)
        }
        pending.append(task)
    }

    private func process(number: Int, segment: E2ESegment, wav: URL, queuedAt: TimeInterval) async {
        let queueWait = ProcessInfo.processInfo.systemUptime - queuedAt
        let audioEnd = segment.endTime
        let (end, wallEnd) = Self.conversionQueue.sync {
            (sessionStart + audioEnd, wallClockByAudioSample.first(where: { Double($0.0) / 16_000 >= audioEnd })?.1)
        }
        var lang = ""
        var original = ""
        var translated = ""
        var trFirst: TimeInterval?
        var trFull: TimeInterval?
        var textElapsed: TimeInterval?
        var firstCharElapsed: TimeInterval?
        var ttsStart: TimeInterval?
        var voiceElapsed: TimeInterval?
        var mem = ""
        var errorText = ""
        var asrDuration: TimeInterval?
        do {
            if !noiseReady {
                await withCheckedContinuation { continuation in
                    if noiseReady { continuation.resume() } else { modelReadyWaiters.append(continuation) }
                }
            }
            if let modelLoadFailed { throw NSError(domain: "FunASR", code: 1, userInfo: [NSLocalizedDescriptionKey: modelLoadFailed]) }
            let result = try await engine.recognize(url: wav)
            original = result.text; asrDuration = result.seconds; mem = fmt(result.memory)
            if original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                errorText = "empty_asr"
            } else {
                let han = original.filter(\.isChinese).count
                let nonspace = original.filter { !$0.isWhitespace }.count
                lang = han * 10 >= nonspace * 3 ? "zh" : "en"
                await MainActor.run { self.transcript = original }
                do {
                    let (value, first, full) = try await translate(original, target: lang == "zh" ? "英文" : "中文", endTime: end)
                    translated = value; trFirst = first; trFull = full
                    textElapsed = max(0, ProcessInfo.processInfo.systemUptime - end)
                    firstCharElapsed = max(0, (trFirst ?? 0) + (ProcessInfo.processInfo.systemUptime - end - full))
                    await MainActor.run { self.translation = translated }
                    if translated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { errorText = "empty_translation" }
                    else if ttsEnabled {
                        let voiceName = lang == "zh" ? "en-US" : "zh-CN"
                        if let voice = AVSpeechSynthesisVoice(language: voiceName) ?? AVSpeechSynthesisVoice(language: "en-US") {
                            if let didStart = await speak(translated, voice: voice) {
                                ttsStart = didStart - speechCallTime
                                voiceElapsed = didStart - end
                            } else { errorText = lastPlayFailure.map { "tts_play_exception: \($0)" } ?? ttsFailureReason ?? (speechTimedOut ? "tts_timeout" : (ttsBufferCount == 0 ? "tts_no_audio" : "tts_cancelled")) }
                        } else { errorText = "voice_nil" }
                    }
                } catch { errorText = "translation_error: \(error.localizedDescription)" }
            }
        } catch { errorText = "asr_error: \(error.localizedDescription)" }

        let row: [String] = [
            String(number), wav.lastPathComponent, modeAtStart, String(silenceAtStart), lang, original, translated,
            fmt(segment.samples), fmt(queueWait), asrDuration.map { fmt($0) } ?? "", trFirst.map { fmt($0) } ?? "",
            trFull.map { fmt($0) } ?? "", ttsStart.map { fmt($0) } ?? "", textElapsed.map { fmt($0) } ?? "",
            firstCharElapsed.map { fmt($0) } ?? "", voiceElapsed.map { fmt($0) } ?? "", mem, errorText, wallEnd.map(fmt) ?? "", fmt(audioEnd)
        ]
        appendRow(row)
        await MainActor.run {
            self.rows.insert(Row(id: number, lang: lang, original: original, translated: translated, segmentTime: self.fmt(segment.samples), voiceTime: voiceElapsed.map(self.fmt) ?? "", error: errorText), at: 0)
            if self.rows.count > 20 { self.rows.removeLast(self.rows.count - 20) }
        }
    }

    private func translate(_ text: String, target: String, endTime: TimeInterval) async throws -> (String, TimeInterval, TimeInterval) {
        guard let url = URL(string: relayURL) else { throw URLError(.badURL) }
        var request = URLRequest(url: url); request.httpMethod = "POST"; request.timeoutInterval = 90
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["text": text, "target": target])
        let begin = ProcessInfo.processInfo.systemUptime
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        var data = Data(); var first: TimeInterval?; var decoder = UTF8StreamDecoder(); var visible = ""
        for try await byte in bytes {
            if first == nil { first = ProcessInfo.processInfo.systemUptime - begin }
            data.append(byte)
            let updated = decoder.append([byte])
            if updated != visible { visible = updated; await MainActor.run { self.translation = visible } }
        }
        guard let value = decoder.finish() else { throw URLError(.cannotDecodeContentData) }
        return (value, max(0, first ?? 0), ProcessInfo.processInfo.systemUptime - begin)
    }

    private func installCaptureTap() -> Bool {
        let input = audio.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0, let newConverter = AVAudioConverter(from: format, to: Self.captureTargetFormat) else { return false }
        Self.conversionQueue.sync { self.inputFormat = format; self.converter = newConverter }
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            Self.conversionQueue.sync {
                guard let converted = self.convertTo16k(buffer, eos: false) else { return }
                let now = ProcessInfo.processInfo.systemUptime
                self.inputFrames += Int64(buffer.frameLength)
                self.inputSeconds += Double(buffer.frameLength) / buffer.format.sampleRate
                self.ingestCaptured(converted, now: now)
            }
        }
        tapInstalled = true
        return true
    }

    private func ingestCaptured(_ samples: [Float], now: TimeInterval) {
        if !firstTapAudioSeen {
            firstTapAudioSeen = true
            firstTapWall = now
            sessionStart = now - inputSeconds
        }
        outputSamples += Int64(samples.count)
        wallClockByAudioSample.append((outputSamples, now - sessionStart))
        if now - lastAudioReport >= 10 && !samples.isEmpty {
            lastAudioReport = now
            let line = String(format: "audio_clock input=%.3fs output=%.3fs wall=%.3fs\n", inputSeconds, Double(outputSamples)/16_000, now-(firstTapWall ?? now))
            DispatchQueue.main.async { [weak self] in self?.log += line }
        }
        stateLock.lock(); let allowed = acceptingAudio; stateLock.unlock()
        if allowed && !samples.isEmpty { audioContinuation?.yield(samples) }
    }

    private func feedRecordedFiles() async {
        var noiseState: UInt64 = 0x4f1bbcdc
        func noise(_ count: Int) -> [Float] {
            (0..<count).map { _ in
                noiseState = noiseState &* 2862933555777941757 &+ 3037000493
                let uniform = Double((noiseState >> 33) & 65535) / 32767.5 - 1
                return Float(uniform * 0.0005011872 * 1.7320508)
            }
        }
        func feed(_ samples: [Float]) async -> Bool {
            for start in stride(from: 0, to: samples.count, by: 1_600) {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return false }
                guard !Task.isCancelled else { return false }
                let end = min(samples.count, start + 1_600)
                let block = Array(samples[start..<end])
                Self.conversionQueue.sync {
                    inputFrames += Int64(block.count)
                    inputSeconds += Double(block.count) / 16_000
                    ingestCaptured(block, now: ProcessInfo.processInfo.systemUptime)
                }
            }
            return true
        }
        guard await feed(noise(24_000)) else { return }
        for name in ["zh_01", "en_01", "zh_02", "en_02", "zh_03", "en_03"] {
            guard !Task.isCancelled else { return }
            guard let url = Bundle.main.url(forResource: name, withExtension: "wav", subdirectory: "recordings/1m") ?? Bundle.main.url(forResource: name, withExtension: "wav") else {
                log += "file_test_missing \(name)\n"
                continue
            }
            do {
                let file = try AVAudioFile(forReading: url)
                guard let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else { log += "file_test_read_error \(name) buffer\n"; continue }
                try file.read(into: input)
                let samples: [Float]?
                if input.format == Self.captureTargetFormat, let channel = input.floatChannelData?[0] {
                    samples = Array(UnsafeBufferPointer(start: channel, count: Int(input.frameLength)))
                } else if let converter = AVAudioConverter(from: input.format, to: Self.captureTargetFormat) {
                    samples = convertTo16k(input, converter: converter, inputFormat: input.format, eos: true)
                } else {
                    samples = nil
                }
                guard let samples, !samples.isEmpty else { log += "file_test_read_error \(name) conversion\n"; continue }
                log += "file_test_feed \(name).wav \(fmt(samples))s\n"
                guard await feed(noise(32_000) + samples + noise(32_000)) else { return }
                // The last yielded block must be consumed before taking a snapshot of the queue.
                let target = Self.conversionQueue.sync { outputSamples }
                while Self.conversionQueue.sync(execute: { consumedSamples < target }) {
                    do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
                }
                guard !Task.isCancelled else { return }
                await pending.last?.value
                guard !Task.isCancelled else { return }
                while speaking {
                    do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                }
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                log += "file_test_done \(name).wav\n"
            } catch { log += "file_test_read_error \(name) \(error.localizedDescription)\n" }
        }
        guard !Task.isCancelled else { return }
        log += "file_test_done\n"
        fileFeeder = nil
        stop()
    }

    private func handleEngineConfigurationChange() {
        let session = AVAudioSession.sharedInstance()
        let route = session.currentRoute.outputs.map { "\($0.portType.rawValue):\($0.portName)" }.joined(separator: ",")
        log += "engine_config_change running=\(audio.isRunning) route=\(route) mode=\(session.mode.rawValue) inSR=\(audio.inputNode.outputFormat(forBus: 0).sampleRate)\n"
        guard running || processing || speechTesting else { return }
        if renderContinuation != nil { log += "tts_interrupted_by_config_change\n"; ttsFailureReason = "tts_interrupted"; finishRender(nil) }
        restoreAudioEngine()
    }

    private func restoreAudioEngine() {
        guard running || processing || speechTesting else { return }
        guard engineRestarts < 5 else {
            log += "engine_restart_skipped too_many\n"
            if renderContinuation != nil { ttsFailureReason = "tts_interrupted"; finishRender(nil) }
            if running { stop() }
            return
        }
        engineRestarts += 1
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            if tapInstalled {
                audio.inputNode.removeTap(onBus: 0)
                tapInstalled = false
                let installed = speechTesting ? installSpeechTestTap() : (running && installCaptureTap())
                guard installed else {
                    log += "engine_restart_failed tap_format\n"
                    if running { stop() }
                    return
                }
            }
            audio.prepare()
            try audio.start()
            playerNode.stop()
            log += "engine_restart_ok\n"
        } catch {
            log += "engine_restart_failed \(error.localizedDescription)\n"
            if running { stop() }
        }
    }

    private func installSpeechTestTap() -> Bool {
        let input = audio.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { return false }
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { _, _ in }
        tapInstalled = true
        return true
    }

    private func removeTapIfInstalled() {
        guard tapInstalled else { return }
        audio.inputNode.removeTap(onBus: 0)
        tapInstalled = false
    }

    private func makeEngine() {
        if let audioConfigurationObserver { NotificationCenter.default.removeObserver(audioConfigurationObserver) }
        audio = AVAudioEngine()
        tapInstalled = false
        playerNode = AVAudioPlayerNode()
        audio.attach(playerNode)
        audio.connect(playerNode, to: audio.mainMixerNode, format: Self.speechTargetFormat)
        _ = audio.inputNode
        let engineID = ObjectIdentifier(audio)
        audioConfigurationObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: audio, queue: nil) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, ObjectIdentifier(self.audio) == engineID else { return }
                self.handleEngineConfigurationChange()
            }
        }
    }

    private func registerAudioNotifications() {
        interruptionObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: AVAudioSession.sharedInstance(), queue: nil) { [weak self] note in
            let rawType = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            DispatchQueue.main.async { self?.handleAudioInterruption(rawType) }
        }
    }

    private func handleAudioInterruption(_ rawType: UInt?) {
        guard let rawType, let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
        if type == .began {
            log += "audio_interruption_began\n"
            if renderContinuation != nil { ttsFailureReason = "tts_interrupted"; finishRender(nil) }
        } else if type == .ended {
            log += "audio_interruption_ended\n"
            restoreAudioEngine()
        }
    }

    private func speak(_ text: String, voice: AVSpeechSynthesisVoice) async -> TimeInterval? {
        let preSession = AVAudioSession.sharedInstance()
        let preRoute = preSession.currentRoute.outputs.map { "\($0.portType.rawValue):\($0.portName)" }.joined(separator: ",")
        log += "tts_pre_state \(playerStateDescription()) mode=\(preSession.mode.rawValue) route=\(preRoute)\n"
        delayedUnpause?.cancel()
        speaking = true
        await pipeline.setPaused(true)
        lastPlayFailure = nil
        ttsFailureReason = nil
        let utterance = AVSpeechUtterance(string: text); utterance.voice = voice; let callTime = ProcessInfo.processInfo.systemUptime
        speechCallTime = callTime
        renderID += 1
        let utteranceID = renderID
        ttsBufferCount = 0; ttsFrameCount = 0; ttsFirstSchedule = nil; speechTimedOut = false; renderDone = false; scheduledBuffers = 0; playedBuffers = 0
        voiceConverter = nil
        let result: (TimeInterval, TimeInterval)? = await withCheckedContinuation { continuation in
            renderContinuation = continuation
            renderStartTimeout = Task { @MainActor [weak self] in try? await Task.sleep(for: .seconds(3)); guard !Task.isCancelled, let self, self.renderID == utteranceID else { return }; self.finishRender(nil, timedOut: true) }
            renderFinishTimeout = Task { @MainActor [weak self] in try? await Task.sleep(for: .seconds(30)); guard !Task.isCancelled, let self, self.renderID == utteranceID else { return }; self.finishRender(nil, timedOut: true) }
            speech.write(utterance) { [weak self] buffer in
                guard let self, let pcm = buffer as? AVAudioPCMBuffer else { return }
                DispatchQueue.main.async {
                    guard self.renderID == utteranceID, self.renderContinuation != nil else { return }
                    if pcm.frameLength == 0 {
                        if let tail = self.renderBuffer(pcm, endOfStream: true), tail.frameLength > 0 { self.scheduleRenderBuffer(tail, callTime: callTime, renderID: utteranceID) }
                        self.renderDone = true; if self.scheduledBuffers == 0 { self.finishRender(nil) } else { self.finishRenderIfReady(callTime: callTime, renderID: utteranceID) }; return
                    }
                    if let converted = self.renderBuffer(pcm, endOfStream: false), converted.frameLength > 0 { self.scheduleRenderBuffer(converted, callTime: callTime, renderID: utteranceID) }
                }
            }
        }
        voiceConverter = nil; guard let result else { return nil }; let duration = String(format: "%.3f", Double(ttsFrameCount) / 24_000.0); log += "TTS write buffers=\(ttsBufferCount) duration=\(duration)s\n"; return callTime + result.0
    }

    private func scheduleRenderBuffer(_ buffer: AVAudioPCMBuffer, callTime: TimeInterval, renderID: Int) {
        guard renderID == self.renderID, renderContinuation != nil else { return }
        guard audio.isRunning else {
            ttsFailureReason = "tts_engine_not_running"
            log += "tts_engine_not_running\n"
            finishRender(nil)
            return
        }
        scheduledBuffers += 1; if scheduledBuffers == 1 { renderStartTimeout?.cancel() }; ttsBufferCount += 1; ttsFrameCount += AVAudioFramePosition(buffer.frameLength); if ttsFirstSchedule == nil { ttsFirstSchedule = ProcessInfo.processInfo.systemUptime }
        let stateBefore = playerStateDescription()
        let player = playerNode
        let failure = HarkTryObjC {
            self.playerNode.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self, self.renderID == renderID, self.renderContinuation != nil else { return }
                    self.playedBuffers += 1
                    self.finishRenderIfReady(callTime: callTime, renderID: renderID)
                }
            }
            if !player.isPlaying { player.play() }
        }
        if let failure {
            lastPlayFailure = failure
            log += "tts_play_exception \(failure)\n"
            log += "tts_play_state_before \(stateBefore)\n"
            log += "tts_play_state_after \(playerStateDescription())\n"
            finishRender(nil)
        }
    }
    private func playerStateDescription() -> String {
        var text = ""
        let failure = HarkTryObjC {
            let session = AVAudioSession.sharedInstance()
            let route = session.currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: ",")
            let inputs = session.currentRoute.inputs.map { $0.portType.rawValue }.joined(separator: ",")
            let attached = playerNode.engine != nil
            var connections = "detached"
            var playerFormat = "-"
            if attached {
                connections = audio.outputConnectionPoints(for: playerNode, outputBus: 0).map { point in
                    "\(point.node.map { String(describing: type(of: $0)) } ?? "nil"):\(point.bus)"
                }.joined(separator: ",")
                let format = playerNode.outputFormat(forBus: 0)
                playerFormat = "\(format.sampleRate)/\(format.channelCount)"
            }
            let mixer = audio.mainMixerNode.outputFormat(forBus: 0)
            let output = audio.outputNode.outputFormat(forBus: 0)
            let input = audio.inputNode.outputFormat(forBus: 0)
            text = "engineRunning=\(audio.isRunning) playerAttached=\(attached) playerPlaying=\(playerNode.isPlaying) playerOut=[\(connections)] playerFmt=\(playerFormat) mixerOut=\(mixer.sampleRate)/\(mixer.channelCount) outputNode=\(output.sampleRate)/\(output.channelCount) input=\(input.sampleRate)/\(input.channelCount) cat=\(session.category.rawValue) mode=\(session.mode.rawValue) out=\(route) in=\(inputs) sessionSR=\(session.sampleRate) restarts=\(engineRestarts) running=\(running) processing=\(processing)"
        }
        if let failure { text += " state_exception=\(failure)" }
        return text
    }
    private func finishRenderIfReady(callTime: TimeInterval, renderID: Int) {
        guard renderID == self.renderID, renderDone, scheduledBuffers > 0, playedBuffers == scheduledBuffers else { return }
        let started = ttsFirstSchedule ?? ProcessInfo.processInfo.systemUptime
        finishRender((started - callTime, ProcessInfo.processInfo.systemUptime - callTime))
    }
    private func finishRender(_ value: (TimeInterval, TimeInterval)?, timedOut: Bool = false) {
        guard let continuation = renderContinuation else { return }
        renderContinuation = nil
        if timedOut { speechTimedOut = true; speech.stopSpeaking(at: .immediate) }
        if value == nil {
            speech.stopSpeaking(at: .immediate)
            playerNode.stop()
        }
        renderStartTimeout?.cancel(); renderFinishTimeout?.cancel()
        continuation.resume(returning: value)
        log += "tts_post engineRunning=\(audio.isRunning) ok=\(value != nil)\n"
        releaseSpeakingAfterDelay()
    }
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        guard activeSpeechID == ObjectIdentifier(utterance) else { return }
        speechStartTimeout?.cancel(); speechStartTimeout = nil
        log += "TTS didStart\n"
        startContinuation?.resume(returning: ProcessInfo.processInfo.systemUptime)
        startContinuation = nil
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) { guard activeSpeechID == ObjectIdentifier(utterance) else { return }; speechEnded(cancelled: false) }
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) { guard activeSpeechID == ObjectIdentifier(utterance) else { return }; speechEnded(cancelled: true) }
    private func speechEnded(cancelled: Bool) {
        speechStartTimeout?.cancel(); speechStartTimeout = nil
        speechFinishTimeout?.cancel(); speechFinishTimeout = nil
        if let continuation = startContinuation { continuation.resume(returning: nil); startContinuation = nil }
        let completion = finishContinuation; finishContinuation = nil
        completion?.resume(returning: !cancelled)
        releaseSpeakingAfterDelay()
        if cancelled { log += "TTS didCancel\n" } else { log += "TTS didFinish\n" }
    }

    private func releaseSpeakingAfterDelay() {
        delayedUnpause?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let utteranceID = self.renderID
            Task {
                guard self.renderID == utteranceID, self.renderContinuation == nil else { return }
                await self.pipeline.setPaused(false)
                if self.renderID == utteranceID { self.speaking = false }
            }
        }
        delayedUnpause = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(200), execute: work)
    }

    func upload() async {
        guard !running else { status = "请先停止再上传"; return }
        guard FileManager.default.fileExists(atPath: zipURL.path), let csv = try? Data(contentsOf: csvURL), let zip = try? Data(contentsOf: zipURL) else { status = "CSV 或 WAV ZIP 不存在"; return }
        status = "上传 CSV…"
        let tag = "e2e5_\(sessionName)"
        let csvResult = await CSVUploader.uploadFile(data: csv, filename: csvURL.lastPathComponent, tag: tag, contentType: "text/csv; charset=utf-8")
        status = "CSV：\(csvResult)；上传 ZIP…"
        let zipResult = await CSVUploader.uploadFile(data: zip, filename: zipURL.lastPathComponent, tag: tag, contentType: "application/zip")
        status = "CSV：\(csvResult)\nZIP：\(zipResult)"
    }

    private func makeZip() {
        do {
            if FileManager.default.fileExists(atPath: zipURL.path) { try FileManager.default.removeItem(at: zipURL) }
            let files = (try? FileManager.default.contentsOfDirectory(at: outDir, includingPropertiesForKeys: nil)) ?? []
            let entries = try files.filter { $0.pathExtension.lowercased() == "wav" }.map { (name: $0.lastPathComponent, data: try Data(contentsOf: $0)) }
            try ZipWriter.write(files: entries, to: zipURL)
        } catch { status = "ZIP 生成失败：\(error.localizedDescription)" }
    }

    private static let conversionQueue = DispatchQueue(label: "com.kenzhao.appleasrtest.e2e-convert", qos: .userInitiated)
    private func convertTo16k(_ buffer: AVAudioPCMBuffer, eos: Bool) -> [Float]? {
        guard let converter, let inputFormat else { return nil }
        return convertTo16k(buffer, converter: converter, inputFormat: inputFormat, eos: eos)
    }

    private func convertTo16k(eos: Bool) -> [Float]? {
        guard let converter, let inputFormat else { return nil }
        guard let empty = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: 1) else { return nil }
        empty.frameLength = 0
        return convertTo16k(empty, converter: converter, inputFormat: inputFormat, eos: eos)
    }

    private func convertTo16k(_ buffer: AVAudioPCMBuffer, converter: AVAudioConverter, inputFormat: AVAudioFormat, eos: Bool) -> [Float]? {
        let capacity = AVAudioFrameCount(max(64, Double(max(1, buffer.frameLength)) * 16_000 / inputFormat.sampleRate + 256))
        guard let output = AVAudioPCMBuffer(pcmFormat: Self.captureTargetFormat, frameCapacity: capacity) else { return nil }
        var supplied = false; var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if supplied || (eos && buffer.frameLength == 0) { status.pointee = eos ? .endOfStream : .noDataNow; return nil }
            supplied = true; status.pointee = .haveData; return buffer
        }
        guard error == nil, let channel = output.floatChannelData?[0] else { return nil }
        return Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
    }

    private func renderBuffer(_ input: AVAudioPCMBuffer, endOfStream: Bool) -> AVAudioPCMBuffer? {
        if !endOfStream && input.format == Self.speechTargetFormat { return input }
        guard !endOfStream || voiceConverter != nil else { return nil }
        if voiceConverter == nil { voiceConverter = AVAudioConverter(from: input.format, to: Self.speechTargetFormat) }
        guard let converter = voiceConverter else { return nil }
        let capacity = AVAudioFrameCount(max(64, Double(max(1, input.frameLength)) * 24_000 / max(1, input.format.sampleRate) + 256))
        guard let output = AVAudioPCMBuffer(pcmFormat: Self.speechTargetFormat, frameCapacity: capacity) else { return nil }
        var supplied = false; var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if supplied || (endOfStream && input.frameLength == 0) { status.pointee = endOfStream ? .endOfStream : .noDataNow; return nil }
            supplied = true; status.pointee = .haveData; return input
        }
        return error == nil && output.frameLength > 0 ? output : nil
    }
    private func writeWav(_ values: [Float], to url: URL) throws {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(values.count)), let channel = buffer.floatChannelData?[0] else { throw CocoaError(.fileWriteUnknown) }
        buffer.frameLength = AVAudioFrameCount(values.count)
        values.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: values.count) }
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
    }

    private func appendRow(_ fields: [String]) { append(fields.map { "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"" }.joined(separator: ",")) }
    private func append(_ line: String) {
        guard let data = (line + "\n").data(using: .utf8) else { return }
        if !FileManager.default.fileExists(atPath: csvURL.path) { try? Data((header + "\n").utf8).write(to: csvURL, options: .atomic) }
        do { let file = try FileHandle(forWritingTo: csvURL); try file.seekToEnd(); try file.write(contentsOf: data); try file.close() }
        catch { status = "CSV 写入失败：\(error.localizedDescription)" }
    }
    private func fmt(_ value: Double) -> String { String(format: "%.3f", value) }
    private func fmt(_ values: [Float]) -> String { fmt(Double(values.count) / 16_000) }
    private static func stamp() -> String { let formatter = DateFormatter(); formatter.dateFormat = "yyyyMMdd-HHmmss"; return formatter.string(from: Date()) }
}

private extension Character {
    var isChinese: Bool { unicodeScalars.contains { $0.value >= 0x4e00 && $0.value <= 0x9fff } }
}
