//
//  UIProbe.swift
//  仅 DEBUG 生效的「跟手静止态」取色探针（不进 Release，用户看不到）。
//
//  为什么要它：模拟器注入不了触摸（Mac 没给辅助访问权限），而"拖动到一半还没松手"
//  恰恰是产品挑出颜色不对的那个状态。这里用环境变量把 deck 钉在某个拖动进度上，
//  并把一切会逐帧变化的量（蓄力弹簧 transform、呼吸动画、照片内容）全部固定，
//  好让 iOS 截图能和 Demo 截图**逐像素**比对。
//
//  用法（xcrun simctl launch --console-pty 时带上）：
//    SIMCTL_CHILD_SC_PROBE_DRAG=-0.5   左滑到阈值 50%、不松手
//    SIMCTL_CHILD_SC_PROBE_FLAT=1      照片换成纯灰 #808080、transform 归零、呼吸钉在首帧
//    SIMCTL_CHILD_SC_PROBE_SAMPLE=1    强制示例图片模式（不用相册权限）
//

import UIKit

enum UIProbe {

    #if DEBUG
    private static func env(_ key: String) -> String? {
        let v = ProcessInfo.processInfo.environment[key]
        return (v?.isEmpty ?? true) ? nil : v
    }

    /// 拖动进度（带方向）：-0.5 = 左滑到阈值一半。nil = 不启用探针
    static let dragRatio: CGFloat? = {
        guard let s = env("SC_PROBE_DRAG"), let v = Double(s) else { return nil }
        return CGFloat(v)
    }()
    /// 钉死一切逐帧量，方便取色
    static let flat: Bool = env("SC_PROBE_FLAT") == "1"
    /// 强制示例图片模式
    static let forceSample: Bool = env("SC_PROBE_SAMPLE") == "1"
    /// 退回 v7 的渐变写法（终点用 `UIColor.clear` = **透明黑**），用来在同一个包里
    /// 同时量到「改前」和「改后」的 RGB。只有探针会用。
    static let legacyClearStops: Bool = env("SC_PROBE_LEGACY_OV") == "1"
    /// v12 真机自动验收：自动处理 N 张，中途开一次待删清单、组末自动长按预览。
    ///
    /// 为什么要它：A（有些图糊）/C（待删清单糊）/D（确认页糊）只有在**真实相册**上才复现，
    /// 而这台 Mac 的 Xcode 没登开发者账号，`com.swipeclean.scuitests.xctrunner` 签不出
    /// 描述文件 → 真机跑不了 XCUITest。于是让 App 自己把这一趟走完，把每一张的
    /// 交付像素打进 `Documents/sc-trace.log`。**整趟只标记与跳过，绝不删任何照片。**
    static let sweep: Int? = {
        guard let s = env("SC_SWEEP"), let v = Int(s) else { return nil }
        return v
    }()
    /// v14：`SC_PITCH=<maxCombo>` —— 把「连击 → 音高」映射表算出来落日志，并在试听声道上
    /// 按 320ms 一声放一遍（验证连续升调既单调又不刺耳）。
    static let pitchRamp: Int? = {
        guard let s = env("SC_PITCH"), let v = Int(s) else { return nil }
        return v
    }()
    /// v14：`SC_ZOOM=<倍数>` —— 启动后在当前卡片上做一次缩放（脚本捏不出两根手指），
    /// 把"缩放后取到的高清像素"打进日志。
    static let zoomProbe: CGFloat? = {
        guard let s = env("SC_ZOOM"), let v = Double(s) else { return nil }
        return CGFloat(v)
    }()
    /// v17：`SC_WARMRUN=<云端图张数>` —— 启动就跑一次「多下载一些到手机」，把 `SC_WARM` 全套
    /// 埋点落进日志。为什么要它：那颗按钮在设置页里，真机跑不了 XCUITest（这台 Mac 的
    /// Xcode 没登开发者账号，`…xctrunner` 签不出描述文件），命令行也造不出点按；而
    /// 「Live 有没有下全」「下完闸口认不认」只有在**真实 iCloud 相册**上才验得到。
    /// 它调的就是设置页那颗按钮同一条路（`start(target:)`），只把 300 的额度调小，
    /// 不额外开后门。v17-17 起额度的单位是"要下的云端图张数"（本机已有的跳过、不占额度）。
    static let warmRun: Int? = {
        guard let s = env("SC_WARMRUN"), let v = Int(s) else { return nil }
        return v
    }()
    /// v17：`SC_WARMEST=1` —— 只跑设置页那两个「大约」数的估算（`SC_EST` 埋点），不下载。
    static let warmEstimate: Bool = env("SC_WARMEST") == "1"
    /// v14：`SC_COLD=<下标>` 或 `SC_COLD=deep`（随机深库位置）—— 启动就把游标推到冷区，
    /// 省掉往容器里塞 progress.json 那一步。和设置页那颗 DEBUG 按钮同一个入口。
    static let coldZone: String? = env("SC_COLD")
    /// v14-18：`SC_VDRAG=-400,400,-400` —— 依次做几次**纵向**手势（负 = 上滑 / 正 = 下滑，
    /// 单位 pt，是"手指真实位移"而不是带阻尼后的值），每次之间隔 1.6s。
    ///
    /// 为什么要它：用户报的「往下滑滑不动」只发生在真机的真实相册上，而这台 Mac 的 Xcode
    /// 没登开发者账号、真机跑不了 XCUITest，命令行也造不出 `UITouch`。这个探针不伪造触摸，
    /// 它直接驱动 `DeckView` 内部那台状态机（和 `touchesMoved` 的纵向分支同一段算式，
    /// 再调同一个 `finishDrag()`），所以量到的就是真实路径的结果。
    static let vdrag: [CGFloat]? = {
        guard let s = env("SC_VDRAG") else { return nil }
        let list = s.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        return list.isEmpty ? nil : list.map { CGFloat($0) }
    }()
    /// v14-23：`SC_SHOTAT=3,10,40` —— 在启动后第 3/10/40 秒各截一张全屏，写进
    /// `Documents/shot-t<秒>.png`。
    ///
    /// 为什么要它：现有 `SCShot.capture` 只挂在询问页 / 终局页 / 离线空态三个 onAppear 上，
    /// 恰恰**拍不到"界面卡住"那一刻**（那时候一个页面都没弹）。而这台 Mac 上没有
    /// idevicescreenshot、devicectl 也不提供截屏，跑批时外部看不到屏幕。
    static let shotAt: [Double]? = {
        guard let s = env("SC_SHOTAT") else { return nil }
        let list = s.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        return list.isEmpty ? nil : list
    }()
    /// v15.2：`SC_JLOOP=<按住毫秒>` 或 `SC_JLOOP=<按住毫秒>,demo` —— 真机取证「叫」连发节奏。
    ///
    /// 为什么要它：用户报的是「第一次触发的叫 和 一直不放手的叫叫叫 之间有停顿」，
    /// 而这台 Mac 真机跑不了 XCUITest（签名限制，见 SweepProbe 文件头）、命令行也造不出
    /// 长按不放的 `UITouch`。这个探针直接驱动**手势音频时间线本体**
    /// （`start()` → `jiaoStart()` → 按住 → `jiaoStop()`，和真手指走的是同一段代码），
    /// 跑完把 `RhythmEngine.currentTrace()` 里每一声的引擎时刻与间隔落进 `sc-trace.log`。
    /// 加 `,demo` 则把连发切回 Demo 的起步加速曲线，用来在**同一台机器**上做改前/改后对照。
    /// 整趟只发声，不碰任何照片、不动进度。
    static let jiaoLoop: (holdMs: Double, demoAccel: Bool)? = {
        guard let s = env("SC_JLOOP") else { return nil }
        let parts = s.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let hold = Double(parts.first ?? "") else { return nil }
        return (hold, parts.contains("demo"))
    }()
    #else
    static let dragRatio: CGFloat? = nil
    static let flat = false
    static let forceSample = false
    static let legacyClearStops = false
    static let sweep: Int? = nil
    static let pitchRamp: Int? = nil
    static let zoomProbe: CGFloat? = nil
    static let coldZone: String? = nil
    static let vdrag: [CGFloat]? = nil
    static let shotAt: [Double]? = nil
    static let jiaoLoop: (holdMs: Double, demoAccel: Bool)? = nil
    #endif

    static var active: Bool { dragRatio != nil }
}

// MARK: - DEBUG 埋点日志（验收用）

/// 只在 DEBUG 里往 App 容器的 `Documents/sc-trace.log` 追加一行。
///
/// 为什么要落文件：XCUITest 跑的时候，被测 App 是**另一个进程**，它的 `print`
/// 既不进测试日志也不进 xcodebuild 输出；而 Live Photo 的"自动播是否静音 / 点击那遍
/// 是否有声"这类事实只有 App 自己知道。落到容器里，跑完用
/// `xcrun simctl get_app_container <udid> <bundle> data` 取出来就是实测证据。
/// Release 下这个类型的方法体是空的，一行都不写。
enum SCTrace {
    static func log(_ line: String) {
        #if DEBUG
        guard let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        else { return }
        let url = dir.appendingPathComponent("sc-trace.log")
        let stamped = String(format: "%.3f %@\n", Date().timeIntervalSince1970, line)
        if let data = stamped.data(using: .utf8) {
            if let fh = try? FileHandle(forWritingTo: url) {
                fh.seekToEndOfFile()
                try? fh.write(contentsOf: data)
                try? fh.close()
            } else {
                try? data.write(to: url)
            }
        }
        print(line)
        #endif
    }
}
