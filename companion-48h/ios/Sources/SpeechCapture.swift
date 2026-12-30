import AVFoundation
import Foundation
import Speech

/// 原生语音识别：页面按一下麦克风，说完把整句回填到输入框。
/// 取最终结果优先，用户提前停也把已有的部分结果交出去——空手而归最恼人。
final class SpeechCapture {

    private let engine = AVAudioEngine()
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var onResult: ((String) -> Void)?
    private var onError: ((String) -> Void)?
    private var partial = ""
    private var finished = true
    private var generation = UUID()
    private var tapInstalled = false

    func start(onResult: @escaping (String) -> Void, onError: @escaping (String) -> Void) {
        cancel()
        self.onResult = onResult
        self.onError = onError
        self.partial = ""
        self.finished = false
        let generation = self.generation

        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            DispatchQueue.main.async {
                guard let self, self.generation == generation else { return }
                guard status == .authorized else {
                    self.fail("没有语音识别权限")
                    return
                }
                self.requestMic { granted in
                    guard self.generation == generation else { return }
                    guard granted else { self.fail("没有麦克风权限"); return }
                    self.begin()
                }
            }
        }
    }

    func cancel() {
        guard !finished else { return }
        finished = true
        generation = UUID()
        if engine.isRunning {
            engine.stop()
        }
        if tapInstalled { engine.inputNode.removeTap(onBus: 0); tapInstalled = false }
        request?.endAudio()
        task?.cancel()
        task = nil
        request = nil
        onResult = nil
        onError = nil
        partial = ""
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: - 内部

    private func requestMic(_ done: @escaping (Bool) -> Void) {
        if AVAudioApplication.shared.recordPermission == .granted { done(true); return }
        AVAudioApplication.requestRecordPermission { done($0) }
    }

    private func begin() {
        guard let recognizer, recognizer.isAvailable else {
            fail("这台设备暂时用不了语音识别")
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: [.duckOthers])
            try session.setActive(true, options: .notifyOthersOnDeactivation)

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            // 设备支持端上识别就端上跑，省流量也快；不支持再回退系统服务
            request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
            self.request = request

            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { return fail("麦克风不可用") }
            input.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in
                request.append(buffer)
            }
            tapInstalled = true
            engine.prepare()
            try engine.start()

            task = recognizer.recognitionTask(with: request) { [weak self] result, error in
                guard let self, !self.finished, self.request === request else { return }
                if let result {
                    self.partial = result.bestTranscription.formattedString
                    if result.isFinal {
                        self.finish(self.partial)
                        return
                    }
                }
                if error != nil {
                    // 识别服务出错时，把已经听到的半句交出去，比空手强
                    self.finish(self.partial)
                }
            }
        } catch {
            fail("麦克风启动失败")
        }
    }

    private func finish(_ text: String) {
        guard !finished else { return }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let emit = onResult
        let reportError = onError
        cancel()
        if clean.isEmpty { reportError?("没听清，再说一次") } else { emit?(clean) }
    }

    private func fail(_ message: String) {
        guard !finished else { return }
        let reportError = onError
        cancel()
        reportError?(message)
    }
}
