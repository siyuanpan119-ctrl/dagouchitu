//
//  GestureTypes.swift
//  手势语义类型 —— 与 Demo 的 DIR / drag.axis 对齐
//  来源: app.js:93 `DIR = { L: -1, R: 1 }` / app.js:484 轴向锁定
//

import CoreGraphics
import Foundation

/// 删除方向。**只影响动效方向与触感镜像，绝不参与连击逻辑**（`←←←←` 与 `←→←→` 完全等价）。
/// 来源: app.js:42-43 与 README「一、手势与安全约束」
enum SwipeSide: String {
    case left = "L"
    case right = "R"

    /// Demo 的 dir：左 = -1，右 = +1
    var dir: CGFloat { self == .left ? -1 : 1 }
}

/// 主轴仲裁结果：一旦锁定就不再切换。来源: app.js:482-487
enum SwipeAxis {
    case horizontal
    case vertical
}

/// 纵向手势（抖音式）。来源: app.js:529-537
enum VerticalIntent {
    /// 上滑 = 前进到下一张（当前这张往上飞出，下一张从下方顶上来）
    case forward
    /// 下滑 = 回看上一张
    case back
    case none
}

/// 一次手势结束时交给业务层的完整信息
struct SwipeCommit {
    let side: SwipeSide
    /// 切割线几何所需：按下点在卡片内的相对位置（0~1）
    let anchor: CGPoint
    /// 手指轨迹倾角（deg，已按 Demo 夹到 ±26° 并叠了 ±2.5° 抖动）
    let tiltDeg: CGFloat
}
