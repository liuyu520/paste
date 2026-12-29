import AVFoundation

/// 系统语音可替换，和通知环境一样。冒烟测试只记录文案，不调用语音合成。
struct BatterySpeechEnvironment {
    var speak: (String) -> Void
    var stop: () -> Void

    static let live = Self(
        speak: { BatterySpeechPlayer.shared.speak($0) },
        stop: { BatterySpeechPlayer.shared.stop() }
    )
    static let isolated = Self(speak: { _ in }, stop: {})
}

/// 长时间持有同一个合成器。健康电量的周期检查不会创建语音引擎。
/// 只从主线程的电量告警入口调用，因此不必把闭包标成 MainActor。
final class BatterySpeechPlayer {
    static let shared = BatterySpeechPlayer()
    private var synthesizer: AVSpeechSynthesizer?

    func speak(_ message: String) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !message.isEmpty else { return }
        let synthesizer = synthesizer ?? AVSpeechSynthesizer()
        self.synthesizer = synthesizer
        // 立即检查可能赶上上一句还没说完，替换而不是排队。
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        let utterance = AVSpeechUtterance(string: message)
        utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        utterance.prefersAssistiveTechnologySettings = false
        synthesizer.speak(utterance)
    }

    func stop() {
        dispatchPrecondition(condition: .onQueue(.main))
        guard let synthesizer, synthesizer.isSpeaking else { return }
        synthesizer.stopSpeaking(at: .immediate)
    }
}
