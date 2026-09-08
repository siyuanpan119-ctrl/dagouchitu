//
//  SoundPacks.swift
//  音包 / 音节定义 —— 逐条移植自 Demo 的 data.js
//
//  素材来源：B 站官方小玩具「大狗大狗叫叫叫」(Dagou-Tap, 作者 MarkCup)
//  仅用于内部手感验证；正式上线必须替换为自录或已授权素材。（来源: data.js:74-80 注释）
//

import Foundation

/// 一个音节：wav 素材 + 源音高 + 五声音阶四档目标音 + 两个切片长度
struct Syllable: Hashable {
    /// 与 wav 文件同名（Resources/sfx/bark/<key>.wav）
    let key: String
    /// 原作实测的样本源音高（MIDI，加权中位数）—— 反推 playbackRate 的分母。来源: data.js:83-88
    let sourceMidi: Double
    /// 固定 A 小调五声音阶目标音，四个档位（数组顺序从高到低，index 3 最接近原声）。来源: data.js:92-102
    let targetMidi: [Int]
    /// 整段长度（组末最后一声拉长用）。来源: data.js:124-134
    let dur: Double
    /// 短击切片长度（从 0 起，保留攻击瞬态）。来源: data.js:124-134
    let hitDur: Double

    /// playbackRate = 2 ^ ((targetMidi - sourceMidi) / 12)
    /// 注意：iOS 侧用 AVAudioUnitVarispeed —— 变速同时变调，与 Web 的 playbackRate 语义一致。
    /// （绝不能用 AVAudioUnitTimePitch，那会保持音高。）来源: data.js:91 / rhythm.js:114
    func rate(forMidi midi: Double) -> Double {
        pow(2.0, (midi - sourceMidi) / 12.0)
    }

    /// 取第 idx 档目标音（越界自动夹住）。来源: rhythm.js:110-113 `midiAt()`
    func midi(atTier idx: Int) -> Double {
        let i = max(0, min(targetMidi.count - 1, idx))
        return Double(targetMidi[i])
    }

    /// 同一次滑动内"逐声上行"最多能走几级（四档 → 3 级）
    var maxStepUp: Int { max(0, targetMidi.count - 1) }

    /// v14 连续升调：**这是音高的唯一出口**（节奏音包）。
    ///
    /// midi = target[3]（最低档，最接近原声）
    ///      + comboSemis（连击的连续偏移，0.7 半音/连、封顶 12，来源 rhythm.js:477）
    ///      + 同一次滑动内逐声上行的五声音阶级差（target[3-stepUp] - target[3]）
    /// 最后一律钉在 `Tune.Rhythm.scaleCeilingMidi`（84 = C6，data.js SCALE_MAX_IDX）以下，
    /// 保证不会因为"高连击 + 连发上行"叠加成刺耳。
    ///
    /// 为什么不改成 `AVAudioUnitTimePitch`：整条时间线的切片长度（`hitDur`、组末三连的
    /// [0,198,342]ms 与 0.207s 尾音）都是按 **rate 变速** 的时长算出来的，换成保持音高的
    /// 变调器等于把时序全部改掉；而且 TimePitch 是频域处理、有算法延迟，与"音必须跟手"
    /// 这条红线冲突。变速（`AVAudioUnitVarispeed`）与 Web 的 `playbackRate` 语义一致、零额外延迟。
    func midi(comboSemis: Double, stepUp: Int) -> Double {
        let base = Double(targetMidi[targetMidi.count - 1])
        let rung = max(0, min(maxStepUp, stepUp))
        let ladder = Double(targetMidi[targetMidi.count - 1 - rung]) - base
        return min(Tune.Rhythm.scaleCeilingMidi, base + comboSemis + ladder)
    }

    var resourceName: String { key }
}

/// 音包：三个"节奏音包"共用同一条时间线；单音包不进时间线
struct SoundPack: Identifiable, Hashable {
    enum Kind: Hashable { case rhythm, mono }

    let id: String
    let kind: Kind
    let name: String
    /// syls[0] + syls[1] = 起手连读的两个音节；release = 越阈值后连发、组末爆三连的那个音节
    let syllables: [String]
    let release: String?

    var isRhythm: Bool { kind == .rhythm }
}

enum SoundLibrary {

    /// 九个真实音节。dur / hitDur 由离线包络分析定位（来源: data.js:110-134）
    static let syllables: [String: Syllable] = {
        func syl(_ key: String, _ source: Double, _ target: [Int], _ dur: Double, _ hitDur: Double? = nil) -> Syllable {
            Syllable(key: key, sourceMidi: source, targetMidi: target, dur: dur, hitDur: hitDur ?? dur)
        }
        let list: [Syllable] = [
            // 大狗大狗叫叫叫
            syl("da",   71.1950846771,      [79, 76, 72, 69], 0.235),          // G5, E5, C5, A4
            syl("gou",  65.5950930881,      [72, 69, 67, 64], 0.188),          // C5, A4, G4, E4
            syl("jiao", 71.1226079346,      [79, 76, 72, 69], 0.443, 0.34),    // G5, E5, C5, A4
            // 哈基米
            syl("ha",   72.6652936920031,   [81, 79, 76, 72], 0.121),          // A5, G5, E5, C5
            syl("ji",   67.55506219280217,  [74, 72, 69, 67], 0.173),          // D5, C5, A4, G4
            syl("mi",   65.47641325112846,  [72, 69, 67, 64], 0.515, 0.38),    // C5, A4, G4, E4
            // 叮咚鸡
            syl("dingdongji_ding", 68.72369809072657, [76, 74, 72, 69], 0.279, 0.24), // E5, D5, C5, A4
            syl("dingdongji_dong", 68.20736701647688, [74, 72, 69, 67], 0.212),       // D5, C5, A4, G4
            syl("dingdongji_ji",   69.48535473104747, [79, 76, 74, 72], 0.503, 0.40)  // G5, E5, D5, C5
        ]
        return Dictionary(uniqueKeysWithValues: list.map { ($0.key, $0) })
    }()

    /// A 小调五声音阶阶梯（E4 → G6），只作为音高设计的参照表保留。来源: data.js:107-108
    static let scale: [Int] = [64, 67, 69, 72, 74, 76, 79, 81, 84, 86, 88, 91]
    static let scaleMaxIndex = 8

    /// 四个可选音包（设置里只有这四项）。来源: data.js:139-176
    static let packs: [SoundPack] = [
        SoundPack(id: "pack:dagou", kind: .rhythm, name: "大狗大狗叫叫叫 🐶",
                  syllables: ["da", "gou", "jiao"], release: "jiao"),
        SoundPack(id: "pack:hajimi", kind: .rhythm, name: "哈基米 🐱",
                  syllables: ["ha", "ji", "mi"], release: "mi"),
        SoundPack(id: "pack:dingdongji", kind: .rhythm, name: "叮咚鸡 🐔",
                  syllables: ["dingdongji_ding", "dingdongji_dong", "dingdongji_ji"], release: "dingdongji_ji"),
        // v9：「单音包 · 安静对照」里的"对照"是调音时的说法，用户只需要知道它更安静
        SoundPack(id: "pack:mono", kind: .mono, name: "轻轻一声",
                  syllables: [], release: nil)
    ]

    static let defaultPackID = "pack:dagou"   // 来源: app.js:73 `CFG.sfx = 'pack:dagou'`

    /// 单音包用的「气泡 Pop」：Web 是 Web Audio 实时合成（audio.js:322-331 builders.pop，
    /// sine 880Hz → 180Hz 指数下扫、attack 4ms / decay 100ms），iOS 侧改成启动时程序生成
    /// 一段 0.16s 的采样再走同一套串行调度器，语义一致。变调用 rate = 2^(semis/12)。
    static let synthPop = Syllable(key: "synth_pop", sourceMidi: 69,
                                   targetMidi: [69, 69, 69, 69], dur: 0.16, hitDur: 0.16)

    static func pack(id: String) -> SoundPack {
        packs.first { $0.id == id } ?? packs[0]
    }

    static func syllable(_ key: String?) -> Syllable? {
        guard let key else { return nil }
        return syllables[key]
    }

    /// 起手连读的两个音节。来源: rhythm.js:102-105 `leadSyls()`
    static func leadSyllables(of pack: SoundPack) -> (Syllable, Syllable)? {
        guard pack.syllables.count >= 2,
              let a = syllable(pack.syllables[0]),
              let b = syllable(pack.syllables[1]) else { return nil }
        return (a, b)
    }

    /// 循环音节（大狗包就是「叫」）。来源: rhythm.js:106-109 `loopSyl()`
    static func loopSyllable(of pack: SoundPack) -> Syllable? {
        if let r = pack.release { return syllable(r) }
        return syllable(pack.syllables.last)
    }

    /// 一个音包要预加载的所有素材。来源: data.js:293-296 `srcsOf()`
    static func syllables(of pack: SoundPack) -> [Syllable] {
        pack.syllables.compactMap { syllable($0) }
    }

    /// 所有需要预热的素材（三个节奏音包合计 ~450KB）。来源: app.js:1546-1549
    static var allSyllables: [Syllable] {
        packs.flatMap { syllables(of: $0) }
    }
}
