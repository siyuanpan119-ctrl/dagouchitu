# 大狗吃图 iOS 源码

## 环境要求

- macOS
- Xcode 16 或更高版本
- iOS 17+

工程以 Swift / SwiftUI 为主，手势、逐帧动画和部分特效使用 UIKit、Core Animation 与 `CADisplayLink`，没有第三方依赖。

## 运行

### 模拟器

```bash
./scripts/build_sim.sh
```

也可以直接用 Xcode 打开 `SwipeClean.xcodeproj`，选择任意 iPhone 模拟器运行。没有相册权限时，可在 App 中选择“先用示例图片试手感”。

### 真机

1. 用 Xcode 打开 `SwipeClean.xcodeproj`；
2. 选中 `SwipeClean` Target；
3. 在 **Signing & Capabilities** 中选择自己的开发团队；
4. 如果 Bundle ID 冲突，将 `com.swipeclean.m1` 改成自己的唯一标识；
5. 连接 iPhone 并运行。

也可以构建不签名的真机包：

```bash
./scripts/build_app.sh
```

## 核心交互

| 手势 | 行为 |
|---|---|
| 左滑 / 右滑 | 标记当前照片待删除，不立即删除 |
| 上滑 | 前进到下一张 |
| 下滑 | 回看上一张 |
| 双指缩放 | 查看当前照片细节 |

滑完一组后进入确认页；只有点击删除并通过 iOS 系统确认弹窗，照片才会被删除。

## 当前照片顺序

默认按照片创建时间从新到旧展示。也可切换伪乱序：截图 35%、最近 30 天 25%、老照片 20%、大文件 10%、其他 10%，同一类别最多连续出现两张。

为了避免用户基于模糊图片做删除决定，只有达到清晰度要求的照片才能进入可滑队列；云端照片未准备好时会暂缓，继续寻找后续可用的高清照片。

## 主要目录

```text
SwipeClean/
├── Album/       # PhotoKit、排序、高清闸口、iCloud 下载
├── Audio/       # 音频节奏与调度
├── Deck/        # 卡片与手势
├── FX/          # 切图和屏幕特效
├── Haptics/     # 触感
├── Session/     # 进度与会话状态
├── Settings/    # 用户设置
├── Trash/       # 系统删除入口
├── UI/          # SwiftUI 界面
└── Resources/   # 音频和示例图片
```

手感参数集中在 `SwipeClean/Support/TuningConstants.swift`。

## 隐私

- 无账号、无开发者服务器、无第三方统计 SDK；
- 相册内容只通过系统 PhotoKit 在设备本地处理；
- 本地仅保存浏览进度、待删标记和用户设置；
- 删除只通过 `PHAssetChangeRequest.deleteAssets` 发起，并由 iOS 展示系统确认弹窗。

## 许可证

本源码快照暂未附带开源许可证。
