# 大狗吃图

一款用滑动手势整理 iPhone 相册的原生 iOS App。

- 左右滑：把当前照片加入待删清单
- 上滑：下一张
- 下滑：回看上一张
- 组末统一确认；真正删除必须再次经过 iOS 系统弹窗
- 只展示达到清晰度要求的照片
- 支持 iCloud 照片、离线续滑、Live Photo、双指缩放
- Swift / SwiftUI + UIKit，iOS 17+，无第三方依赖

## 下载源码

- 网页右上角选择 **Code → Download ZIP**；或
- 使用 Git 克隆：

```bash
git clone https://github.com/siyuanpan119-ctrl/dagouchitu.git
cd dagouchitu/ios-app
open SwipeClean.xcodeproj
```

首次运行时，在 Xcode 的 **Signing & Capabilities** 中选择你自己的开发团队。详细构建方法见 [`ios-app/README.md`](ios-app/README.md)。

> 仓库提供的是源代码，不包含已签名的 IPA；安装到真机需要使用自己的 Apple ID 签名。

## 目录

```text
.
├── ios-app/       # 大狗吃图 iOS 源码
├── index.html     # 支持与帮助页面
└── privacy.html   # 隐私政策
```

## 隐私与删除安全

- 照片只通过 Apple PhotoKit 在设备本地处理，不上传到开发者服务器；
- 左右滑只会标记，不会立即删除照片；
- 真正删除必须经过 iOS 系统确认弹窗；
- 被删除的照片会进入系统“最近删除”，可在系统保留期内恢复。

[支持与帮助](https://siyuanpan119-ctrl.github.io/dagouchitu/) · [隐私政策](https://siyuanpan119-ctrl.github.io/dagouchitu/privacy.html)

## 许可证

本仓库暂未附带开源许可证。
