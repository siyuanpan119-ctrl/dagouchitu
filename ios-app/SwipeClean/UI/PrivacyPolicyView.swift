//
//  PrivacyPolicyView.swift
//  隐私政策（App 内可读的全文）
//
//  为什么要有这一屏：
//    上架要求「App 里能找到隐私政策」，而这个 App 的隐私说明本身很短 ——
//    它不联网、不上传、不要账号。与其塞一个外链（断网/域名过期就变成死链，
//    审核也会挑），不如把全文直接放在 App 里，设置页一点就能读到。
//
//  正文只有一份真值：`PrivacyPolicy.sections`。仓库里 `handoff/privacy-policy.md`
//  是同一份文字的 Markdown 版，给 App Store Connect 填「隐私政策网址」时用。
//  改文案时两处要一起改（就两处，别再复制第三份）。
//

import SwiftUI

// MARK: - 正文

enum PrivacyPolicy {

    /// 更新日期跟着正文一起维护 —— 用户看的是这一行，不是 git log
    static let updatedAt = "2026 年 8 月"

    struct Section: Identifiable {
        let id = UUID()
        let title: String
        let body: String
    }

    static let intro = "「大狗吃图」是一个纯本机的相册清理工具。它不联网、不上传照片、不需要注册。"

    static let sections: [Section] = [
        .init(title: "我们收集什么",
              body: "什么都不收集。App 没有服务器，也没有接任何第三方统计、广告或崩溃采集。你在 App 里做的一切都留在这台设备上。"),
        .init(title: "照片怎么用",
              body: "相册权限只用来做两件事：把照片显示在卡片上给你看；在你按下删除并在系统弹窗上再次确认之后，请系统把这些照片移到「最近删除」。照片不会被复制、导出或上传。"),
        .init(title: "删除是不是立刻发生",
              body: "不是。左滑只是先标记，标记的照片会进「待删清单」，随时可以恢复。真正的删除由 iOS 自己执行，删掉的照片会在系统相册的「最近删除」里保留 30 天，在那之前都还能捞回来。"),
        .init(title: "本机存了什么",
              body: "只存你的偏好设置（音效、震动、每组张数、排序方式）和浏览进度（哪些照片已经看过），用来让你下次打开能接着上次继续。这些数据存在 App 自己的沙盒里，卸载 App 就一起消失。"),
        .init(title: "网络",
              body: "App 自己不发起任何网络请求。如果某张照片只存在 iCloud 上，取原图是 iOS 的相册服务在做，走的是你和 Apple 之间的链路，我们看不到也拿不到。"),
        .init(title: "儿童与追踪",
              body: "没有广告、没有跨 App 追踪、没有设备指纹，也不会请求「允许追踪」。"),
        .init(title: "权限可以随时收回",
              body: "在 iOS 的「设置 › 隐私与安全性 › 照片」里可以随时改成「不允许」或只选部分照片。收回之后 App 会停在权限说明页，已经做过的标记不会被偷偷执行。")
    ]

    static let contact = "有问题可以在 App Store 的评价里留言，或通过商店页面的开发者联系方式找我们。"
}

// MARK: - 界面

struct PrivacyPolicyView: View {

    let onClose: () -> Void

    /// 版本号从 Info.plist 读，不写死 —— 写死的版本号一定会和实际发版不一致
    private var versionLine: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "-"
        let build = info?["CFBundleVersion"] as? String ?? "-"
        return "版本 \(short)（\(build)）"
    }

    var body: some View {
        ZStack(alignment: .top) {
            Tune.c(Tune.Chrome.appBg).ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("隐私政策")
                        .font(.system(size: 22, weight: .demo(css: 800)))
                        .foregroundStyle(Tune.c(Tune.Chrome.txt))
                        .padding(.top, 26)

                    Text("更新于 \(PrivacyPolicy.updatedAt) · \(versionLine)")
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(Tune.c(Tune.Chrome.txt).opacity(Tune.Chrome.txt3Alpha))
                        .padding(.top, 6)

                    Text(PrivacyPolicy.intro)
                        .font(.system(size: 13, weight: .regular))
                        .lineSpacing(5)
                        .foregroundStyle(Tune.c(Tune.Chrome.txt).opacity(Tune.Chrome.txt2Alpha))
                        .padding(.top, 16)

                    ForEach(PrivacyPolicy.sections) { section in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(section.title)
                                .font(.system(size: 13.5, weight: .demo(css: 700)))
                                .foregroundStyle(Tune.c(Tune.Chrome.txt))
                            Text(section.body)
                                .font(.system(size: 12.5, weight: .regular))
                                .lineSpacing(5)
                                .foregroundStyle(Tune.c(Tune.Chrome.txt).opacity(Tune.Chrome.txt2Alpha))
                        }
                        .padding(.top, 20)
                    }

                    Text(PrivacyPolicy.contact)
                        .font(.system(size: 11.5, weight: .regular))
                        .lineSpacing(4)
                        .foregroundStyle(Tune.c(Tune.Chrome.txt).opacity(Tune.Chrome.txt3Alpha))
                        .padding(.top, 26)
                        .padding(.bottom, 40)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 22)
                .padding(.top, 40)      // 让正文从关闭按钮下面开始
            }

            // 关闭：右上角一颗，和面板里的 ✕ 同一个手感
            HStack {
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Tune.c(Tune.Chrome.txt).opacity(Tune.Chrome.txt2Alpha))
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(Color.white.opacity(0.07)))
                }
                .accessibilityLabel("关闭")
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
        }
    }
}
