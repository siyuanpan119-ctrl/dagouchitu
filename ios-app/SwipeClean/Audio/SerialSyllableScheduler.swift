//
//  SerialSyllableScheduler.swift
//  串行音节调度器 —— 逐条移植自 Demo 的 audio.js
//
//  ============================================================
//  Demo（Web Audio）与 iOS（AVAudioEngine）的对应关系：
//    AudioContext.currentTime      → AVAudioTime / mach host time（本文件的 now()）
//    createBufferSource + start(t) → AVAudioPlayerNode.scheduleBuffer(at: AVAudioTime)
//    playbackRate                  → AVAudioUnitVarispeed.rate（变速同时变调，语义一致）
//    GainNode 包络（attack/release）→ 直接把包络**烘进 PCM 切片**（采样级精确，绝不爆音）
//    cancelAndHoldAtTime + ramp    → 每个 voice 独占一个 AVAudioMixerNode，用 2ms 步长 ramp 近似
//    DelayNode + feedback + lowpass→ AVAudioUnitDelay（delayTime / feedback / lowPassCutoff / wetDryMix）
//  ============================================================
//
//  核心不变量（来源: audio.js:9-16 与 README「串行音节调度器」一节）：
//    起始时间 = max(计划时间, 声道护栏 guard + gap, 上一声起点 + MIN_STEP)
//      · protect 音节（大 / 狗 / 落定叫 / 组末末声）把 guard 推到自己的结束时间 —— 一定完整播完；
//      · 非 protect 音节（叫连发 / 组末三连前两声）允许被下一声在 CUT_REL(20ms) 内淡出接续；
//    **同一时刻只允许一个音节在响**（同一声道内）。
//
//  v15 唯一的例外：`preempt` 抢播（只给「越过删除阈值的第一声叫」）—— 它不排队，就在最早
//    可播的采样点起。v15.1 修正了它的代价分摊：
//      · 非 protect 的上一声（前一声「叫」）按 CUT_REL 接续淡出 —— 该让的让；
//      · protect 音节（「大」「狗」= 品牌识别音）**既不丢也不截断**，照原样播完，
//        必要时与第一声「叫」短暂并响。「同一时刻只有一声」这条不变量在抢播这一瞬间
//        主动让位给"狗必须完整"，是**明知的取舍**，不是漏洞。
//

import AVFoundation
import Foundation
import os.log

// MARK: - 一次发声的记录（对应 audio.js 的 voice 记录）

final class Voice {
    let tag: String
    let channel: String
    let isProtected: Bool
    /// 可闻起点（engine 秒）
    var t: Double
    /// 可闻结束（被接续淡出截短后会改写）
    var endAt: Double
    /// 资源回收时间（endAt + 余量）
    var end: Double
    var dead = false
    var cut = false
    var peak: Float
    /// 同声道的上一声（releaseGuard 要用它回退）。来源: audio.js:292
    weak var prev: Voice?
    /// 占用的语音池槽位
    fileprivate weak var slot: VoiceSlot?

    init(tag: String, channel: String, isProtected: Bool, t: Double, endAt: Double, peak: Float) {
        self.tag = tag
        self.channel = channel
        self.isProtected = isProtected
        self.t = t
        self.endAt = endAt
        self.end = endAt + 0.1          // 来源: audio.js:290 `end: t + played + 0.1`
        self.peak = peak
    }
}

// MARK: - 语音池槽位：player → varispeed → delay → mixer → mainMixer

fileprivate final class VoiceSlot {
    let index: Int
    let player = AVAudioPlayerNode()
    let varispeed = AVAudioUnitVarispeed()
    let delay = AVAudioUnitDelay()
    let mixer = AVAudioMixerNode()

    /// 该槽位被占用到什么时候（engine 秒）
    var busyUntil: Double = 0
    /// 正在跑的淡出定时器
    var fadeTimer: DispatchSourceTimer?

    init(index: Int) { self.index = index }

    func cancelFade() {
        fadeTimer?.cancel()
        fadeTimer = nil
    }
}

// MARK: - 声道（同一时刻只有一个「当前音节」）

fileprivate final class Channel {
    var last: Voice?
    var guardUntil: Double = 0
}

// MARK: - 一次发声的参数（对应 audio.js sliceAt 的 opt）

struct SliceOptions {
    /// 切片长度（源素材时间，秒）
    var dur: Double
    /// 变调倍率（= playbackRate）
    var rate: Double
    /// 音量
    var volume: Float
    /// 标签：'lead' / 'jiao' / 'land' / 'rel' / 'try'
    var tag: String
    /// 声道名：手势时间线 'main'，试听 'try'
    var channel: String
    /// 与前一音节之间允许的极小间隙（ms，0~20）
    var gapMs: Double
    /// true = 必须完整播完，不允许被后来的音节接续掉
    var isProtected: Bool
    /// 尾音（组末最后一声用）
    var tail: Bool
    /// v15 抢播：**不排队**。护栏一概不等，就在最早可播的采样点起。
    /// v15.1：protect 音节（「大」「狗」）不丢也不截断 —— 它们照原样播完，必要时与这一声并响；
    /// 只有非 protect 的上一声（前一声「叫」）按 CUT_REL(20ms) 接续淡出。
    /// 只有「越过删除阈值的第一声叫」用它 —— 那一声必须与震动同一瞬间。
    var preempt: Bool

    init(dur: Double, rate: Double, volume: Float, tag: String,
         channel: String = SerialSyllableScheduler.mainChannel,
         gapMs: Double = Tune.Audio.defaultGapMs,
         isProtected: Bool = false, tail: Bool = false,
         preempt: Bool = false) {
        self.dur = dur
        self.rate = rate
        self.volume = volume
        self.tag = tag
        self.channel = channel
        self.gapMs = gapMs
        self.isProtected = isProtected
        self.tail = tail
        self.preempt = preempt
    }
}

// MARK: - 调度器

final class SerialSyllableScheduler {

    static let mainChannel = "main"      // 来源: rhythm.js:62 `CH = 'main'`
    static let tryChannel = "try"        // 来源: rhythm.js:63 `CH_TRY = 'try'`

    static let shared = SerialSyllableScheduler()

    private let log = OSLog(subsystem: "com.swipeclean.app", category: "audio")

    private let engine = AVAudioEngine()
    private var slots: [VoiceSlot] = []
    private var buffers: [String: AVAudioPCMBuffer] = [:]
    private var channels: [String: Channel] = [:]
    private var voices: [Voice] = []

    private let lock = NSRecursiveLock()
    /// 淡出 / 收声用的串行队列（不碰主线程）
    private let queue = DispatchQueue(label: "com.swipeclean.app.audio", qos: .userInteractive)

    private var isPrepared = false
    private var hostZero: UInt64 = 0
    private(set) var masterVolume: Float = Tune.Audio.masterGain

    private lazy var canonicalFormat: AVAudioFormat = {
        AVAudioFormat(standardFormatWithSampleRate: Tune.Audio.canonicalSampleRate,
                      channels: AVAudioChannelCount(Tune.Audio.canonicalChannels))!
    }()

    // MARK: 生命周期

    /// 必须在**启动 engine 之前**把全部节点 attach + connect 完（AVAudioEngine 的硬性要求）
    func prepare() {
        lock.lock(); defer { lock.unlock() }
        guard !isPrepared else { return }
        isPrepared = true

        configureSession()
        loadBuffers()

        // ① attach / connect 全部节点
        let main = engine.mainMixerNode
        engine.connect(main, to: engine.outputNode, format: nil)
        for i in 0..<Tune.Audio.voicePoolSize {
            let slot = VoiceSlot(index: i)
            engine.attach(slot.player)
            engine.attach(slot.varispeed)
            engine.attach(slot.delay)
            engine.attach(slot.mixer)
            // 尾音默认全干声（wetDryMix = 0），只有组末末声会临时打开。来源: audio.js:266-282
            slot.delay.wetDryMix = 0
            slot.delay.delayTime = Tune.Rhythm.tailDelay
            slot.delay.feedback = Tune.Rhythm.tailFeedback * 100
            slot.delay.lowPassCutoff = 2400          // 来源: audio.js:272 `lp.frequency.value = 2400`
            slot.mixer.outputVolume = 1
            engine.connect(slot.player, to: slot.varispeed, format: canonicalFormat)
            engine.connect(slot.varispeed, to: slot.delay, format: canonicalFormat)
            engine.connect(slot.delay, to: slot.mixer, format: canonicalFormat)
            engine.connect(slot.mixer, to: main, format: canonicalFormat)
            slots.append(slot)
        }
        main.outputVolume = masterVolume

        // ② 全部连完才 start
        engine.prepare()
        startEngine()
        registerNotifications()
    }

    private func startEngine() {
        guard !engine.isRunning else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            try engine.start()
            hostZero = mach_absolute_time()
            for slot in slots where !slot.player.isPlaying { slot.player.play() }
        } catch {
            os_log("engine start failed: %{public}@", log: log, type: .error, String(describing: error))
        }
    }

    /// AVAudioSession：类别 .playback —— 静音键不掐声（音效就是核心体验）
    private func configureSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            var options: AVAudioSession.CategoryOptions = []
            if Tune.Audio.mixWithOthers { options.insert(.mixWithOthers) }
            try session.setCategory(.playback, mode: .default, options: options)
            // 低延迟：手感 App 绝不能让声音滞后于手指
            try session.setPreferredIOBufferDuration(0.005)
            try session.setActive(true)
        } catch {
            os_log("session config failed: %{public}@", log: log, type: .error, String(describing: error))
        }
    }

    private func registerNotifications() {
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(handleInterruption(_:)),
                       name: AVAudioSession.interruptionNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleRouteChange(_:)),
                       name: AVAudioSession.routeChangeNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleEngineConfigChange(_:)),
                       name: .AVAudioEngineConfigurationChange, object: engine)
    }

    /// 来电 / 闹钟中断：先把所有还在响的收掉（不留幽灵连发），恢复后重启 engine
    @objc private func handleInterruption(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            cancelAll(relMs: Tune.Release.backgroundMs)
        case .ended:
            startEngine()
        @unknown default:
            break
        }
    }

    /// 路由变化（拔耳机）：老设备不可用时立刻收声，避免突然从扬声器爆出来
    @objc private func handleRouteChange(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: raw) else { return }
        if reason == .oldDeviceUnavailable {
            cancelAll(relMs: Tune.Release.backgroundMs)
        }
        startEngine()
    }

    @objc private func handleEngineConfigChange(_ note: Notification) {
        cancelAll(relMs: Tune.Release.backgroundMs)
        startEngine()
    }

    /// 进后台：收声（Demo 的 visibilitychange 分支）。来源: app.js:1645-1647
    func enterBackground() {
        cancelAll(relMs: Tune.Release.backgroundMs)
        engine.pause()
    }

    func enterForeground() {
        startEngine()
    }

    func setMasterVolume(_ v: Float) {
        lock.lock(); defer { lock.unlock() }
        masterVolume = v
        engine.mainMixerNode.outputVolume = v
    }

    // MARK: 时钟

    /// 与 Web 的 `AudioContext.currentTime` 等价：engine 启动后的秒数
    func now() -> Double {
        guard hostZero != 0 else { return 0 }
        return AVAudioTime.seconds(forHostTime: mach_absolute_time())
            - AVAudioTime.seconds(forHostTime: hostZero)
    }

    // MARK: 时钟桥（同帧对齐用）
    //
    // 组末结算要让「菜单动画 / 背景特效 / 音效 / 触感」**同一帧**起跑，
    // 前提是四者的时间轴能互相换算。幸运的是 iOS 上它们本质是同一个 mach 时钟：
    //
    //   CACurrentMediaTime()  ==  AVAudioTime.seconds(forHostTime: mach_absolute_time())
    //   CADisplayLink.targetTimestamp  也在这个基准上
    //   本调度器的 engine 秒数 = 上述值 - hostZero
    //
    // 所以只要暴露 hostZero 的秒数，CADisplayLink 给的"下一帧时刻"就能直接换成
    // 可以喂给 scheduleBuffer 的绝对时刻 —— 精度是采样级（±1/48000s），
    // 而不是 v1 那种 `asyncAfter` 的 ±8ms 抖动。

    /// engine 时间轴的零点，换算成 CACurrentMediaTime 基准的秒数。engine 未启动时返回 nil。
    var hostZeroSeconds: Double? {
        lock.lock(); defer { lock.unlock() }
        guard hostZero != 0 else { return nil }
        return AVAudioTime.seconds(forHostTime: hostZero)
    }

    /// 把 CoreAnimation / CADisplayLink 的时刻换成本调度器的 engine 秒数
    func engineTime(forMediaTime t: Double) -> Double? {
        guard let z = hostZeroSeconds else { return nil }
        return t - z
    }

    /// 把 engine 秒数换回 CACurrentMediaTime 基准
    func mediaTime(forEngineTime t: Double) -> Double? {
        guard let z = hostZeroSeconds else { return nil }
        return t + z
    }

    /// 音频硬件的输出延迟（s）。`scheduleBuffer(at:)` 排的是**送进渲染管线**的时刻，
    /// 声音真正从扬声器出来还要再晚 outputLatency。要和画面对齐就得把它减掉。
    var outputLatencySec: Double {
        guard Tune.Sync.compensateOutputLatency else { return 0 }
        let s = AVAudioSession.sharedInstance()
        return s.outputLatency + s.ioBufferDuration
    }

    /// v16 取证：把**输出通路**的各段延迟拆开报出来（毫秒）。
    /// 注意口径：这是"从 scheduleBuffer 的目标时刻到扬声器出声"这一段能被系统告知的量
    /// （硬件输出延迟 + IO 缓冲）+ 我们自己排程时留的提前量；
    /// **不是**端到端听感延迟（手指触点采样、UIKit 事件派发、蓝牙/AirPods 的额外缓冲都不含在内）。
    func latencyBreakdownMs() -> (output: Double, ioBuffer: Double, scheduleLead: Double,
                                  lookahead: Double, sampleRate: Double) {
        let s = AVAudioSession.sharedInstance()
        return (s.outputLatency * 1000, s.ioBufferDuration * 1000,
                Tune.Audio.scheduleLeadSec * 1000, Tune.Rhythm.scheduleLookaheadMs,
                s.sampleRate)
    }

    private func audioTime(forEngineSeconds t: Double) -> AVAudioTime {
        let host = AVAudioTime.hostTime(forSeconds: AVAudioTime.seconds(forHostTime: hostZero) + t)
        return AVAudioTime(hostTime: host)
    }

    // MARK: 素材

    private func loadBuffers() {
        for syl in SoundLibrary.allSyllables where buffers[syl.key] == nil {
            if let buf = loadBuffer(named: syl.resourceName) {
                buffers[syl.key] = buf
            } else {
                os_log("missing wav: %{public}@", log: log, type: .error, syl.key)
            }
        }
        // 单音包的合成音：程序生成，不占素材。来源: audio.js:322-331 `builders.pop`
        if buffers[SoundLibrary.synthPop.key] == nil {
            buffers[SoundLibrary.synthPop.key] = makeSynthPop()
        }
    }

    /// sine 880Hz → 180Hz 指数下扫，attack 4ms / decay 100ms，总长 0.16s。来源: audio.js:322-331
    private func makeSynthPop() -> AVAudioPCMBuffer? {
        let sr = canonicalFormat.sampleRate
        let total = AVAudioFrameCount(0.16 * sr)
        guard let buf = AVAudioPCMBuffer(pcmFormat: canonicalFormat, frameCapacity: total),
              let data = buf.floatChannelData else { return nil }
        buf.frameLength = total
        let channels = Int(canonicalFormat.channelCount)
        var phase = 0.0
        for i in 0..<Int(total) {
            let t = Double(i) / sr
            // 频率：880 → 180，0.09s 内指数下扫（audio.js 的 exponentialRampToValueAtTime）
            let f = 880 * pow(180.0 / 880.0, min(1, t / 0.09))
            phase += 2 * Double.pi * f / sr
            // 包络：attack 4ms、decay 100ms，峰值 0.9
            let env: Double
            if t < 0.004 { env = t / 0.004 }
            else { env = max(0, pow(1 - min(1, (t - 0.004) / 0.1), 2)) }
            let v = Float(sin(phase) * env * 0.9)
            for c in 0..<channels { data[c][i] = v }
        }
        return buf
    }

    /// 找 wav：同步文件夹机制下资源可能带子目录、也可能被拍平，两种都试
    private func loadBuffer(named name: String) -> AVAudioPCMBuffer? {
        let url = Bundle.main.url(forResource: name, withExtension: "wav", subdirectory: "sfx/bark")
            ?? Bundle.main.url(forResource: name, withExtension: "wav", subdirectory: "Resources/sfx/bark")
            ?? Bundle.main.url(forResource: name, withExtension: "wav")
        guard let url else { return nil }
        do {
            let file = try AVAudioFile(forReading: url)
            let frames = AVAudioFrameCount(file.length)
            guard frames > 0,
                  let raw = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames)
            else { return nil }
            try file.read(into: raw)
            if file.processingFormat == canonicalFormat { return raw }
            return convert(raw, to: canonicalFormat)
        } catch {
            os_log("load wav failed %{public}@: %{public}@", log: log, type: .error,
                   name, String(describing: error))
            return nil
        }
    }

    /// 32k / 48k 素材统一转成 44.1k 立体声 Float32（连接格式必须一致）
    private func convert(_ input: AVAudioPCMBuffer, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let converter = AVAudioConverter(from: input.format, to: format) else { return nil }
        let ratio = format.sampleRate / input.format.sampleRate
        let capacity = AVAudioFrameCount(Double(input.frameLength) * ratio) + 4096
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var fed = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, outStatus in
            if fed {
                outStatus.pointee = .endOfStream
                return nil
            }
            fed = true
            outStatus.pointee = .haveData
            return input
        }
        if status == .error || output.frameLength == 0 { return nil }
        return output
    }

    // MARK: 核心：在绝对时间 when 播放一段切片（对应 audio.js 的 sliceAt）

    @discardableResult
    func slice(_ syllable: Syllable, at when: Double, options opt: SliceOptions) -> Voice? {
        lock.lock(); defer { lock.unlock() }
        guard isPrepared, engine.isRunning, let source = buffers[syllable.key] else { return nil }

        let sr = source.format.sampleRate
        let maxDur = Double(source.frameLength) / sr
        // 来源: audio.js:227-229（off 固定 0，dur 夹在 0.03 ~ 素材长度）
        let dur = max(0.03, min(opt.dur, maxDur))
        let rate = max(0.25, min(4.0, opt.rate))     // AVAudioUnitVarispeed 的合法区间
        let played = dur / rate                       // 变调后的实际时长。来源: audio.js:229

        let nowT = now()
        let lead = Tune.Audio.scheduleLeadSec

        // ---- 串行排队：算出「不会盖住任何人」的起始时间。来源: audio.js:234-246 ----
        // 规则本体在 SerialQueueMath（纯算术，沙箱可直接跑出毫秒数验证）
        let ch = channel(opt.channel)
        let gap = min(max(opt.gapMs / 1000, Tune.Audio.gapRange.lowerBound), Tune.Audio.gapRange.upperBound)
        var prev: Voice?
        if let last = ch.last, !last.dead, last.endAt > nowT { prev = last }
        let t = SerialQueueMath.startTime(
            want: when, now: nowT, lead: lead, gap: gap, minStep: Tune.Audio.minStepSec,
            guardUntil: ch.guardUntil,
            prev: prev.map { SerialQueuePrev(start: $0.t, endAt: $0.endAt, isProtected: $0.isProtected) },
            preempt: opt.preempt)
        if opt.preempt {
            // 抢播时护栏必须一并让出来，否则下面 rec 的 `max(ch.guardUntil, …)` 又会把它抬回去，
            // 连发的后续几声就会被那条陈旧的护栏推后。
            // 注意：让出护栏 ≠ 掐掉那一声 —— 「大 / 狗」的 buffer 早已排进它自己的槽位，
            // 会一路播到自然结束（下面的 cut 只对非 protect 的上一声生效）。
            ch.guardUntil = 0
        }

        // ---- 取一个空闲槽位 ----
        guard let slot = freeSlot(at: t) else {
            os_log("voice pool exhausted", log: log, type: .error)
            return nil
        }

        // ---- 把包络烘进 PCM 切片：3~8ms attack / 20~40ms release，绝不爆音 ----
        guard let shot = renderShot(from: source, dur: dur, rate: rate, volume: opt.volume * masterVolume)
        else { return nil }

        slot.cancelFade()
        slot.mixer.outputVolume = 1
        slot.varispeed.rate = Float(rate)
        slot.delay.wetDryMix = opt.tail ? Tune.Rhythm.tailMix * 100 : 0
        slot.busyUntil = t + played + (opt.tail ? Tune.Rhythm.tailDelay * Double(Tune.Rhythm.tailTaps) : 0) + 0.1

        let rec = Voice(tag: opt.tag, channel: opt.channel, isProtected: opt.isProtected,
                        t: t, endAt: t + played, peak: opt.volume)
        rec.prev = prev
        rec.slot = slot

        slot.player.scheduleBuffer(shot, at: audioTime(forEngineSeconds: t), options: [], completionHandler: nil)

        prune(now: nowT)
        voices.append(rec)

        // 上一声若还会响过新声起点：15~25ms 内把它收掉 —— 接续但不重叠。来源: audio.js:296-297
        // v15.1 硬约束：protect 音节（「大」「狗」= 品牌识别音）**永不截断**。
        // 正常排队时 t 已经在它结束之后，这里根本走不到；抢播时则宁可短暂并响，也不许切它。
        if let p = prev, !p.isProtected, p.endAt > t { cut(p, at: t) }
        ch.last = rec
        if rec.isProtected { ch.guardUntil = max(ch.guardUntil, rec.endAt) }
        return rec
    }

    private func channel(_ name: String) -> Channel {
        if let c = channels[name] { return c }
        let c = Channel()
        channels[name] = c
        return c
    }

    private func freeSlot(at t: Double) -> VoiceSlot? {
        if let free = slots.filter({ $0.busyUntil <= t }).min(by: { $0.busyUntil < $1.busyUntil }) {
            return free
        }
        // 全忙：抢最早结束的那个（正常流程下走不到这里，串行调度器保证同一时刻只有一声）
        return slots.min(by: { $0.busyUntil < $1.busyUntil })
    }

    /// 把「切片 + 包络 + 音量」烘成一个新的 PCM buffer（采样级精确，等价于 Web 的 GainNode 包络）
    /// 来源: audio.js:252-260
    private func renderShot(from source: AVAudioPCMBuffer, dur: Double, rate: Double, volume: Float) -> AVAudioPCMBuffer? {
        let sr = source.format.sampleRate
        let frames = AVAudioFrameCount(min(Double(source.frameLength), dur * sr))
        guard frames > 16,
              let out = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: frames),
              let src = source.floatChannelData,
              let dst = out.floatChannelData
        else { return nil }
        out.frameLength = frames

        let played = dur / rate
        // attack = clamp(played * 0.06, 3ms, 8ms)；release = clamp(played * 0.3, 20ms, 40ms)
        let atkPlayed = min(max(played * Tune.Audio.attackK, Tune.Audio.attackRange.lowerBound),
                            Tune.Audio.attackRange.upperBound)
        let relPlayed = min(max(played * Tune.Audio.releaseK, Tune.Audio.releaseRange.lowerBound),
                            Tune.Audio.releaseRange.upperBound)
        // 包络是按「源素材时间」写进 PCM 的，所以要乘回 rate
        let atkFrames = max(1, Int(atkPlayed * rate * sr))
        let relFrames = max(1, Int(relPlayed * rate * sr))
        let total = Int(frames)
        let bodyEnd = max(atkFrames + 1, total - relFrames)
        let channels = Int(source.format.channelCount)
        let peak = max(volume, 0.0002)

        for c in 0..<channels {
            let s = src[c], d = dst[c]
            for i in 0..<total {
                var g: Float
                if i < atkFrames {
                    g = Float(i) / Float(atkFrames)                       // 线性 attack
                } else if i >= bodyEnd {
                    let k = Float(i - bodyEnd) / Float(max(1, total - bodyEnd))
                    g = powf(1 - k, 2)                                    // 近似指数 release
                } else {
                    g = 1
                }
                d[i] = s[i] * g * peak
            }
        }
        return out
    }

    // MARK: 收声（对应 audio.js 的 cutAt / cancelTag / cancelPending）

    /// 接续淡出：把 v 这一声「收在」绝对时间 at 上。来源: audio.js:115-128
    private func cut(_ v: Voice, at when: Double) {
        guard !v.dead, let slot = v.slot else { return }
        let r = min(Tune.Audio.cutReleaseSec, max(0.015, (when - v.t) * 0.5))
        let start = max(now(), when - r)
        fade(slot: slot, over: max(0.001, when - start), startingAt: start, thenStop: true)
        v.endAt = min(v.endAt, when)
        v.end = min(v.end, when + 0.02)
        v.cut = true
    }

    /// 安全收声：tag 为 nil 表示全部。来源: audio.js:133-161
    /// · 未来才发声的 → 立即掐掉（听不到，也不留幽灵）
    /// · 正在响的 → relMs（20~40ms）淡出
    @discardableResult
    func cancel(tag: String?, relMs: Double = 30) -> Int {
        lock.lock(); defer { lock.unlock() }
        guard isPrepared else { return 0 }
        let nowT = now()
        let rel = min(max(relMs / 1000, Tune.Audio.cancelReleaseRange.lowerBound),
                      Tune.Audio.cancelReleaseRange.upperBound)
        var keep: [Voice] = []
        var n = 0
        for v in voices {
            if let tag, v.tag != tag { keep.append(v); continue }
            if v.end <= nowT { continue }
            n += 1
            if v.t > nowT + 0.004 {
                stopNow(v)                       // 排队项被丢弃：不再挡住后面的音节
                v.endAt = nowT
            } else if let slot = v.slot {
                fade(slot: slot, over: rel, startingAt: nowT, thenStop: true)
                v.endAt = min(v.endAt, nowT + rel)
            }
            v.dead = true
            releaseGuard(v)
        }
        voices = keep
        return n
    }

    /// 只掐「还没发声」的那些（when 在未来）：正在响的一声不动。来源: audio.js:177-196
    @discardableResult
    func cancelPending(tag: String?) -> Int {
        lock.lock(); defer { lock.unlock() }
        guard isPrepared else { return 0 }
        let nowT = now()
        var keep: [Voice] = []
        var n = 0
        for v in voices {
            if (tag != nil && v.tag != tag) || v.t <= nowT + 0.004 { keep.append(v); continue }
            n += 1
            stopNow(v)
            v.dead = true
            v.endAt = nowT
            releaseGuard(v)
        }
        voices = keep
        return n
    }

    @discardableResult
    func cancelAll(relMs: Double = 30) -> Int {
        lock.lock(); defer { lock.unlock() }
        let n = cancel(tag: nil, relMs: relMs)
        channels.removeAll()
        return n
    }

    /// 声道清零：abort / 换组 / 撤销时调用。来源: audio.js:38-41
    func clearChannel(_ name: String?) {
        lock.lock(); defer { lock.unlock() }
        if let name { channels[name] = Channel() } else { channels.removeAll() }
    }

    /// 还在排队（未发声）的音节数。来源: audio.js:199-208
    func pendingCount(tag: String? = nil) -> Int {
        lock.lock(); defer { lock.unlock() }
        let nowT = now()
        return voices.filter { v in
            guard !v.dead else { return false }
            if let tag, v.tag != tag { return false }
            return v.t > nowT + 0.004
        }.count
    }

    func voiceCount() -> Int {
        lock.lock(); defer { lock.unlock() }
        prune(now: now())
        return voices.count
    }

    /// 诊断（v15 抢播取证用）：此刻若**不抢播**地往该声道排一声，会被护栏 / protect 推迟多少毫秒。
    /// 只读，不改任何状态；抢播省下来的就是这个数。走的是 slice() 同一套 SerialQueueMath。
    func queueDelayMs(channel name: String, gapMs: Double = Tune.Rhythm.gapMs) -> Double {
        lock.lock(); defer { lock.unlock() }
        guard let ch = channels[name] else { return 0 }
        let nowT = now()
        let lead = Tune.Audio.scheduleLeadSec
        let gap = min(max(gapMs / 1000, Tune.Audio.gapRange.lowerBound), Tune.Audio.gapRange.upperBound)
        var prev: SerialQueuePrev?
        if let p = ch.last, !p.dead, p.endAt > nowT {
            prev = SerialQueuePrev(start: p.t, endAt: p.endAt, isProtected: p.isProtected)
        }
        let saved = SerialQueueMath.preemptSaving(
            want: nowT + lead, now: nowT, lead: lead, gap: gap, minStep: Tune.Audio.minStepSec,
            guardUntil: ch.guardUntil, prev: prev)
        return saved * 1000
    }

    /// 诊断（v15.1 取证用）：此刻该声道还有多少毫秒的 protect 音节（「大 / 狗」）没播完。
    /// 抢播时这就是"第一声叫与狗并响"的时长上限；只读，不改任何状态。
    func protectedTailMs(channel name: String) -> Double {
        lock.lock(); defer { lock.unlock() }
        let nowT = now()
        var tail: Double = 0
        for v in voices where v.channel == name && v.isProtected && !v.dead {
            tail = max(tail, v.endAt - nowT)
        }
        return max(0, tail * 1000)
    }

    /// 某一声被掐掉后，把它在声道护栏上的份额一并让出来。来源: audio.js:164-173
    private func releaseGuard(_ v: Voice) {
        guard let ch = channels[v.channel] else { return }
        if ch.last === v {
            let nowT = now()
            if let p = v.prev, !p.dead, p.endAt > nowT { ch.last = p } else { ch.last = nil }
        }
        if v.isProtected, ch.guardUntil > v.endAt { ch.guardUntil = v.endAt }
    }

    private func stopNow(_ v: Voice) {
        guard let slot = v.slot else { return }
        slot.cancelFade()
        slot.player.stop()
        slot.player.play()                  // 立刻恢复可排程状态
        slot.mixer.outputVolume = 1
        slot.busyUntil = 0
    }

    private func prune(now nowT: Double) {
        voices = voices.filter { $0.end > nowT }
    }

    /// 用 2ms 步长的定时器近似 Web 的 linearRampToValueAtTime（AVAudioMixerNode 没有采样级 ramp）
    private func fade(slot: VoiceSlot, over duration: Double, startingAt start: Double, thenStop: Bool) {
        slot.cancelFade()
        let step = Tune.Audio.fadeStepSec
        let steps = max(1, Int(duration / step))
        let from = slot.mixer.outputVolume
        let delay = max(0, start - now())
        let timer = DispatchSource.makeTimerSource(queue: queue)
        var i = 0
        timer.schedule(deadline: .now() + delay, repeating: step)
        timer.setEventHandler { [weak slot] in
            guard let slot else { timer.cancel(); return }
            i += 1
            let k = Float(i) / Float(steps)
            slot.mixer.outputVolume = max(0, from * (1 - k))
            if i >= steps {
                timer.cancel()
                if thenStop {
                    slot.player.stop()
                    slot.player.play()
                    slot.mixer.outputVolume = 1
                    slot.busyUntil = 0
                }
                slot.fadeTimer = nil
            }
        }
        slot.fadeTimer = timer
        timer.resume()
    }
}
