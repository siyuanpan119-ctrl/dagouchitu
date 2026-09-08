//
//  TrashSheetView.swift
//  待删清单 —— 对应 Demo 的 #sheet-trash（app.js:1360-1420 renderTrash / restore）
//
//  「待删」只是标记：这一页里每一张都可以随时恢复，一张都还没被删。
//  只有点「提交删除」才会走 PhotoKit 的批量删除（并弹系统确认框）。
//
//  v7 视觉对齐（A46–A52）：
//    · A46 网格固定 **4 列 / gap 7 / 3:4**（之前 `.adaptive(minimum:78)` + 写死高 104，
//      宽高比随列宽漂移，iPad / 大屏上会变成完全不同的密度）
//    · A47 缩略图 `opacity .5` —— 原型里"已标记删除"的视觉语义
//      （**v12 已去掉**：用户明确要求不要蒙层，改成 2px 红内描边表达同一语义）
//    · A49 恢复入口改成每格**底部通栏「恢复」条**，不是右上角一个小图标
//    · A50 按下 `scale(.93)`
//    · A51 面板 84% 高、列表内部滚动、提交按钮吸底 + 渐变遮罩
//    · A52 提交按钮走 `.btn-danger` 渐变（BigButton 的 .danger）
//    · A44 标题「待删清单」+ 右侧摘要「N 张 · 约 X MB」分成两栏
//

import SwiftUI

struct TrashSheetView: View {

    @ObservedObject var session: SessionStore
    let onCommit: () -> Void
    let onClose: () -> Void

    private typealias T = Tune.Chrome.Trash

    /// A46：固定 4 列（`grid-template-columns: repeat(4, 1fr)`），gap 7
    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: T.gap), count: T.columns)
    }

    var body: some View {
        GeometryReader { proxy in
            SheetContainer(title: "待删清单", summary: summary, onClose: onClose) {
                VStack(spacing: 0) {
                    if session.pending.isEmpty {
                        // `.tg-empty { padding: 30px 0; color: var(--txt-3); font-size: 12px }`
                        Text("还没有要删的照片")
                            .font(.system(size: 12, weight: .regular))
                            .foregroundStyle(Tune.c(Tune.Chrome.txt).opacity(Tune.Chrome.txt3Alpha))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 30)
                    } else {
                        ScrollView {
                            LazyVGrid(columns: columns, spacing: T.gap) {
                                ForEach(session.pending) { item in
                                    TrashCell(item: item) { session.restore(item) }
                                }
                            }
                            .padding(.bottom, T.scrollPaddingBottom)
                        }
                        // A51：列表最高到面板 84% 减去标题/按钮，交给外层算；这里给一个上限
                        .frame(maxHeight: proxy.size.height * T.panelMaxHeightRatio - stickyReserve)
                    }

                    // A51：吸底条（`.sheet-foot-sticky`）—— 上方渐变遮罩让列表"滑进"按钮底下
                    stickyFoot
                }
                .padding(.top, Tune.Sheet.headMarginBottomTrash - Tune.Sheet.headMarginBottom)
            }
        }
        #if DEBUG
        // v12 验收：`SC_THUMB trash` 只可能来自这张面板，挂载/卸载点标出来，
        // 免得再出现"日志里有 trash 缩略图、但没人说得清那会儿面板到底开没开"
        .onAppear { SCTrace.log("SC_UI trashMount n=\(session.pending.count)") }
        .onDisappear { SCTrace.log("SC_UI trashUnmount") }
        #endif
    }

    /// 摘要：Demo 是「N 张 · 约 X MB」（`#trash-summary`）
    /// v9：去掉「（估算）」后缀，和卡片信息胶囊同一口径。
    private var summary: String {
        let mb = SizeFormatter.string(megabytes: session.pendingMegabytes)
        return "\(session.pending.count) 张 · 约 \(mb)"
    }

    /// 吸底条 + grip + 标题 + 底部安全区占掉的高度，用来给列表算上限（A51）。
    /// 逐项对着 Demo 的盒子算，不拍脑袋给一个"差不多"的数：
    ///   grip(5 + 6 + 14) + 标题行(17×1.3 + 12) + 吸底条(12 + 54) + 底 padding 20
    private var stickyReserve: CGFloat {
        Tune.Sheet.gripSize.height + Tune.Sheet.gripMarginTop + Tune.Sheet.gripMarginBottom
            + Tune.Sheet.headTitleFontSize * 1.3 + Tune.Sheet.headMarginBottomTrash
            + T.footPaddingTop + Tune.Chrome.Button.primaryHeight
            + Tune.Sheet.panelPaddingBottomMin
    }

    private var stickyFoot: some View {
        // v9.2（用户口径）：「提交删除」是工程师说法（"提交"是我们内部对 PhotoKit 那次
        // 批量请求的叫法），用户只关心"点了就删"。改成「删除 N 张」，和组末确认页那颗
        // 「删除这 N 张」口径一致；空清单时的兜底文案保持「没有要删的」。
        BigButton(title: session.pending.isEmpty ? "没有要删的" : "删除 \(session.pending.count) 张",
                  style: session.pending.isEmpty ? .soft : .danger,
                  action: onCommit)
            .padding(.top, T.footPaddingTop)
            // `linear-gradient(180deg, rgba(14,16,21,0), #0e1015 34%)`
            .background(
                LinearGradient(stops: [
                    .init(color: Tune.c(Tune.Sheet.panelBottomColor).opacity(0), location: 0),
                    .init(color: Tune.c(Tune.Sheet.panelBottomColor), location: T.footGradientStop)
                ], startPoint: .top, endPoint: .bottom)
            )
    }
}

// MARK: - 一格（A46–A50）

/// `.tg-item`：`aspect-ratio 3/4` / `radius 11` / `1px rgba(255,255,255,.1)`
/// + `::after` 的底部通栏「恢复」条（`padding 3px 0`、底 `rgba(0,0,0,.66)`、`9.5px/600` 居中）
/// + `:active { scale(.93) }`
///
/// v12（用户口径：「待删除清单也很糊，放高清图，不要有蒙层遮挡」）：
///   · 去掉照片本身的 `opacity .5`（原型里那层"已标记删除"的压暗）—— 用户明确不要蒙层；
///   · "已标记删除"改成**不压图**的表达：2px 红内描边（`--del-l`，与确认页 tile 选中态、
///     卡片 armed 态同一套语言）。描边画在内侧，不撑大布局、不遮照片内容；
///   · 底部那条「恢复」条是**操作入口**（点整格即恢复），保留 —— 它只占底部一小条，
///     不属于"盖住照片"的蒙层。
private struct TrashCell: View {

    let item: PhotoItem
    let onRestore: () -> Void

    private typealias T = Tune.Chrome.Trash

    /// `--del-l`：与确认页 tile 选中态、卡片 armed 描边完全同色
    private var del: Color {
        Color(red: Tune.Chrome.delL.r, green: Tune.Chrome.delL.g, blue: Tune.Chrome.delL.b)
    }

    var body: some View {
        Button(action: onRestore) {
            // 用一块透明底按 3:4 定尺（`aspect-ratio: 3/4`），图铺满后再裁 ——
            // 直接给 ThumbnailView 加 aspectRatio 会让它按图自身比例撑，格子高度就跟着照片乱跳。
            Color.clear
                .aspectRatio(T.itemAspect, contentMode: .fit)
                .overlay(
                    // v12：照片全彩、零遮挡（原来这里是 `.opacity(T.itemImageAlpha)`）
                    ThumbnailView(item: item, kind: "trash")
                )
                // A49：底部通栏「恢复」条
                .overlay(alignment: .bottom) {
                    Text(T.restoreTitle)
                        .font(.system(size: T.restoreFontSize, weight: .demo(css: 600)))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, T.restoreBarPadding)
                        .background(Color.black.opacity(T.restoreBarAlpha))
                }
                .clipShape(RoundedRectangle(cornerRadius: T.itemCornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: T.itemCornerRadius, style: .continuous)
                        .strokeBorder(Color.white.opacity(T.itemBorderAlpha), lineWidth: 1)
                )
                .overlay(
                    // v12：待删态 = 2px 红内描边（替代被去掉的压暗蒙层）
                    RoundedRectangle(cornerRadius: T.itemCornerRadius, style: .continuous)
                        .strokeBorder(del, lineWidth: Tune.Chrome.Card.armedBorderWidth)
                )
        }
        .buttonStyle(PressScaleStyle(scale: T.itemPressScale))
    }
}

/// 缩略图（走同一套 PhotoKit 取图链路）
///
/// v12：目标像素不再写死。原来固定要 `200×260`，而待删清单 4 列在 iPhone 14 Pro Max 上
/// 一格约 `98×131pt`，3x 屏需要 `294×393` 像素 —— 少要三分之一，再被 `scaledToFill`
/// 拉满，看上去就是糊。现在按**实际显示尺寸 × 屏幕 scale** 要图，并把
/// displayPt / needPx / got / ratio 一起打进 trace，供 handoff/v12-verify 逐条核对。
struct ThumbnailView: View {
    let item: PhotoItem
    /// 只用于日志分类
    var kind: String = "thumb"

    @State private var image: UIImage?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.white.opacity(0.06)
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            // 尺寸也进 id：格子宽度变了（旋转 / iPad 分屏）要重新按新尺寸取一次
            .task(id: "\(item.id)|\(Int(geo.size.width))x\(Int(geo.size.height))") {
                load(display: geo.size)
            }
        }
    }

    @MainActor
    private func load(display: CGSize) {
        guard display.width > 1, display.height > 1 else { return }
        let scale = UIScreen.main.scale
        let target = CGSize(width: (display.width * scale).rounded(),
                            height: (display.height * scale).rounded())
        PhotoLibraryService.shared.requestImage(for: item, targetSize: target) { img, isFinal in
            guard let img else { return }
            let gotW = img.size.width * img.scale
            // 低清占位先显示，高清到了再覆盖；但不要被迟到的低清顶掉高清
            if let current = image, current.size.width * current.scale > gotW { return }
            image = img
            SCTrace.log("SC_THUMB \(kind)"
                        + " displayPt=\(Int(display.width))x\(Int(display.height))"
                        + " needPx=\(Int(target.width))x\(Int(target.height))"
                        + " got=\(Int(gotW))x\(Int(img.size.height * img.scale))"
                        + " ratio=\(String(format: "%.2f", target.width > 0 ? gotW / target.width : 0))"
                        + " final=\(isFinal)")
        }
    }
}
