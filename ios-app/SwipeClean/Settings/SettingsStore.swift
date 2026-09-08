//
//  SettingsStore.swift
//  设置只有三项：音效音包 / 震动预设 / 分组上限滑杆（1~100），UserDefaults 持久化
//  其余参数一律硬编码默认值，不暴露开关。来源: app.js:68-91 `CFG` / `TUNABLE`
//

import Combine
import Foundation

@MainActor
final class SettingsStore: ObservableObject {

    private enum Key {
        static let pack = "swipeclean.sfx"
        static let haptic = "swipeclean.hap"
        static let groupSize = "swipeclean.groupSize"
        static let power = "swipeclean.hapPower"
        // v9 删除：`swipeclean.sampleMode`（示例图片模式）。入口已从设置页撤掉，
        // 老用户盘里可能还留着这个 key，不读也不写，随 App 卸载自然消失。
    }

    private let defaults = UserDefaults.standard

    /// 音包（Demo CFG.sfx）
    @Published var packID: String {
        didSet { defaults.set(packID, forKey: Key.pack) }
    }
    /// 震动预设（Demo CFG.hap）。v2 的 key 是 HapticRecipe.key，
    /// 老版本存的 light/medium/heavy... 由 Tune.Haptics.legacyKeyMap 迁移。
    @Published var hapticKey: String {
        didSet {
            defaults.set(hapticKey, forKey: Key.haptic)
            HapticsService.shared.presetKey = hapticKey
        }
    }
    /// 分组上限（Demo CFG.groupSize，滑杆 1~100）
    @Published var groupSize: Int {
        didSet {
            let clamped = min(max(groupSize, Tune.Session.groupSizeRange.lowerBound),
                              Tune.Session.groupSizeRange.upperBound)
            if clamped != groupSize { groupSize = clamped; return }
            defaults.set(groupSize, forKey: Key.groupSize)
        }
    }
    // v9：「示例图片模式」开关整个删掉（用户要求去掉"预览模式"和它的开关）。
    // 示例图片本身还在，但只由 DEBUG 取色探针 `UIProbe.forceSample` 驱动，
    // 见 SwipeCleanApp.init —— 正常授权路径完全不经过它。

    // ---- 以下是 Demo 里硬编码、不暴露给用户的值。来源: app.js:74-78 ----
    /// CFG.volume = 70 → 0.7
    let volume: Float = Tune.Audio.defaultVolume
    /// 全局震动强度。CFG.pow = 75 → 0.75。
    /// v2 把它从常量改成可调：震动调试面板要能验证"强度不是问题、形态才是问题"，
    /// 而且真机上不同人对绝对强度的偏好差得很远。
    @Published var power: Double {
        didSet {
            defaults.set(power, forKey: Key.power)
            HapticsService.shared.power = power
        }
    }
    var audible: Bool { volume > 0 }

    var pack: SoundPack { SoundLibrary.pack(id: packID) }

    init() {
        packID = defaults.string(forKey: Key.pack) ?? SoundLibrary.defaultPackID
        // v1 存的是 "medium"；legacyKeyMap 会把它迁到 v2 的 "double"
        hapticKey = defaults.string(forKey: Key.haptic) ?? Tune.Haptics.defaultRecipeKey
        let savedPower = defaults.object(forKey: Key.power) as? Double
        power = savedPower ?? Tune.Haptics.defaultPower
        let saved = defaults.integer(forKey: Key.groupSize)
        groupSize = saved == 0 ? Tune.Session.defaultGroupSize : saved

        // 把初值推给服务层：@Published 的 didSet 在 init 里不会触发
        HapticsService.shared.power = power
        HapticsService.shared.presetKey = hapticKey
    }
}
