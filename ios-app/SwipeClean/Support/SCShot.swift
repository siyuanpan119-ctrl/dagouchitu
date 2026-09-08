//
//  SCShot.swift
//  v14-10：真机自证截图（仅 DEBUG）。
//
//  为什么要它：`xcrun devicectl` 没有 screenshot 子命令，这台 Mac 也没有
//  libimobiledevice / brew，所以**真机上没有任何命令行截图通道**。上一轮
//  「终局页 / 首屏询问页截图」就是因此一直缺着，只能写"未验证"。
//  这里换个方向：让 App 在关键浮层出现的那一刻自己把当前窗口渲染成 PNG 落进
//  Documents，再用 `devicectl device copy from` 拉回来 —— 拿到的是真机上
//  真实渲染的那一帧，不是模拟器、也不是拼出来的图。
//

#if DEBUG
import UIKit

enum SCShot {

    /// 同名只抓一次。终局页会随发牌状态反复 re-mount，不设闸的话一秒能抓十几张
    /// 全窗口 PNG（每张 ~1290x2796），把主线程和内存拖垮 —— v14-10 第一版就是
    /// 这么把 App 跑挂的（`sc-trace-OFFLINE.log` 里能看到连续 SC_SHOT 后日志戛然而止）。
    @MainActor
    private static var captured: Set<String> = []

    /// 把当前 key window 渲染成 PNG 写进 `Documents/shot-<name>.png`。
    /// 只在 DEBUG 编译进来；失败只落日志，绝不影响 UI。
    @MainActor
    static func capture(_ name: String) {
        guard !captured.contains(name) else { return }
        captured.insert(name)
        // 浮层是 SwiftUI 的，onAppear 时这一帧还没提交，等一个 runloop 再抓。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            guard let window = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .flatMap({ $0.windows })
                .first(where: { $0.isKeyWindow }) else {
                SCTrace.log("SC_SHOT \(name) 失败（没拿到 key window）")
                return
            }
            let r = UIGraphicsImageRenderer(bounds: window.bounds)
            let img = r.image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            guard let png = img.pngData() else {
                SCTrace.log("SC_SHOT \(name) 失败（PNG 编码为空）")
                return
            }
            let url = FileManager.default
                .urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("shot-\(name).png")
            do {
                try png.write(to: url, options: .atomic)
                SCTrace.log("SC_SHOT \(name) ok bytes=\(png.count)"
                            + " px=\(Int(img.size.width * img.scale))x\(Int(img.size.height * img.scale))")
            } catch {
                SCTrace.log("SC_SHOT \(name) 写盘失败 \(error.localizedDescription)")
            }
        }
    }
}
#endif
