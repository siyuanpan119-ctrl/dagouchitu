//
//  CutGeometry.swift
//  切割线几何 —— 逐条移植自 Demo app.js:690-715 的 cutGeom()
//
//  切割线由手指轨迹决定：过按下点、垂直于滑动方向（倾角取当前方向的**镜像**，
//  这样切口和滑动轨迹「对着劈」），两端收敛在照片 16%~84% 以内，绝不退化成看不见的窄条。
//

import CoreGraphics
import Foundation

struct CutGeometry {

    let size: CGSize
    /// 按下点（卡片坐标系）
    let px: CGFloat
    let py: CGFloat
    /// 斜率（已镜像 + 已收敛）
    let slope: CGFloat
    /// 原始倾角（镜像前）
    let tiltIn: CGFloat
    /// 两端收敛系数（1 = 没被收敛）
    let convergence: CGFloat
    /// 切口相对竖直线的倾角（已镜像），供 CATransform3DMakeRotation 使用
    let degrees: CGFloat
    /// 切口与上 / 下边缘的交点 X
    let xTop: CGFloat
    let xBottom: CGFloat
    /// 切口弦长
    let length: CGFloat
    /// 切割线法线（两片沿它反向分离）
    let nx: CGFloat
    let ny: CGFloat

    init(size: CGSize, anchor: CGPoint, tiltDeg: CGFloat) {
        let W = size.width, H = size.height
        self.size = size
        self.tiltIn = tiltDeg
        // ← 镜像就发生在这里（来源: app.js:692 `deg0 = -tiltIn`）
        let deg0 = -tiltDeg
        let ax = min(max(anchor.x, Tune.FX.anchorXRange.lowerBound), Tune.FX.anchorXRange.upperBound)
        let ay = min(max(anchor.y, Tune.FX.anchorYRange.lowerBound), Tune.FX.anchorYRange.upperBound)
        let pxv = W * ax
        let pyv = H * ay
        var t = tan(min(max(deg0, -Tune.FX.tiltHardClampDeg), Tune.FX.tiltHardClampDeg) * .pi / 180)

        // 收敛倾角：切口在上下两端都必须还留在照片里（16%~84%）。来源: app.js:696-704
        let lo = W * Tune.FX.cutSpanRange.lowerBound
        let hi = W * Tune.FX.cutSpanRange.upperBound
        var k: CGFloat = 1
        func fit(_ x: CGFloat) {
            if x > hi {
                if x - pxv != 0 { k = min(k, (hi - pxv) / (x - pxv)) }
            } else if x < lo {
                if x - pxv != 0 { k = min(k, (lo - pxv) / (x - pxv)) }
            }
        }
        fit(pxv + t * pyv)
        fit(pxv - t * (H - pyv))
        let conv = min(max(k, 0), 1)
        t *= conv

        self.px = pxv
        self.py = pyv
        self.slope = t
        self.convergence = conv
        self.xTop = pxv + t * pyv
        self.xBottom = pxv - t * (H - pyv)
        let lx = xTop - xBottom
        let ly = -H
        let len = sqrt(lx * lx + ly * ly)
        self.length = len > 0 ? len : H
        self.nx = -ly / self.length
        self.ny = lx / self.length
        self.degrees = atan(t) * 180 / .pi
    }

    /// 弦中点（切割线上的视觉中心）
    var midPoint: CGPoint { CGPoint(x: (xTop + xBottom) / 2, y: size.height / 2) }

    /// 左半片多边形（0,0 → xTop,0 → xBottom,H → 0,H）。来源: app.js:733-735
    var leftPolygon: [CGPoint] {
        [CGPoint(x: 0, y: 0), CGPoint(x: xTop, y: 0),
         CGPoint(x: xBottom, y: size.height), CGPoint(x: 0, y: size.height)]
    }
    /// 右半片多边形（xTop,0 → W,0 → W,H → xBottom,H）
    var rightPolygon: [CGPoint] {
        [CGPoint(x: xTop, y: 0), CGPoint(x: size.width, y: 0),
         CGPoint(x: size.width, y: size.height), CGPoint(x: xBottom, y: size.height)]
    }

    /// 沿切割线均匀取点（粒子出生位置）。来源: app.js:776-778
    func pointOnCut(u: CGFloat) -> CGPoint {
        CGPoint(x: xTop + (xBottom - xTop) * u, y: size.height * u)
    }

    /// 手势轨迹 → 倾角（含 ±2.5° 自然抖动）。来源: app.js:564-574 `gesOf()`
    static func tilt(fromTranslation dx: CGFloat, dy: CGFloat) -> CGFloat {
        var tilt: CGFloat = 0
        if dx != 0 || dy != 0 {
            var a = atan2(dy, dx) * 180 / .pi
            while a > 90 { a -= 180 }
            while a < -90 { a += 180 }
            tilt = min(max(a, -Tune.FX.tiltClampDeg), Tune.FX.tiltClampDeg)
        }
        tilt += CGFloat.random(in: -Tune.FX.tiltJitterDeg...Tune.FX.tiltJitterDeg)
        return tilt
    }

    /// 没有轨迹时的随机切口。来源: app.js:576-579 `gesRandom()`
    static func randomGesture() -> (anchor: CGPoint, tilt: CGFloat) {
        (CGPoint(x: CGFloat.random(in: Tune.FX.randomAnchorX),
                 y: CGFloat.random(in: Tune.FX.randomAnchorY)),
         CGFloat.random(in: -Tune.FX.randomTiltDeg...Tune.FX.randomTiltDeg))
    }
}
