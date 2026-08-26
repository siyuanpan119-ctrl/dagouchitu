# 大狗吃图 · 上架用的两个网页

App Store 提交时有两个必填的网址，这两个文件正好各对应一个：

| 文件 | 对应 App Store 字段 | 用途 |
|---|---|---|
| `privacy.html` | **Privacy Policy URL（隐私政策网址）** | 硬性必填，没有过不了审 |
| `index.html` | **Support URL（支持网址）** | 也是必填项，放 FAQ 和联系方式 |

## 先做一件事：填邮箱

两个文件里各有一处 `【请把这里替换成你的联系邮箱】`（英文段落里是 `【replace with your contact email】`），换成你愿意公开的邮箱。审核会看这个字段，随便留个能收到信的就行。

## 挂到 GitHub Pages（网页操作，不用命令行）

1. 打开 https://github.com/new ，仓库名填 `dagouchitu`（或你喜欢的名字），选 **Public**（Pages 免费版必须公开仓库），点 Create。
2. 在新仓库页面点 **uploading an existing file**，把 `index.html` 和 `privacy.html` 两个文件拖进去，Commit。
3. 进 **Settings › Pages**，Source 选 `Deploy from a branch`，Branch 选 `main` + `/ (root)`，Save。
4. 等 1~2 分钟，页面顶部会出现网址：
   - 支持网址：`https://<你的用户名>.github.io/dagouchitu/`
   - 隐私政策网址：`https://<你的用户名>.github.io/dagouchitu/privacy.html`
5. 用手机打开这两个链接确认能正常显示（审核员会真的点开看）。

## 如果你更习惯命令行

```bash
cd <这个目录>
git init -b main
git add index.html privacy.html
git commit -m "大狗吃图：隐私政策与支持页"
git remote add origin https://github.com/<你的用户名>/dagouchitu.git
git push -u origin main
# 然后同样去 Settings › Pages 打开 Pages
```

## 拿到网址之后告诉我

我需要这两个 URL 来做两件事：

1. 填进 App Store Connect 的 App 信息（提交时）；
2. 在 App 内的「设置」里加一条「隐私政策」入口指向它（审核偏好，App 内可达比只在商店页放链接更稳）。

## 内容说明

隐私政策的核心事实（都和代码实际行为一致，没有编）：

- 不收集任何个人信息，无服务器、无账号、无第三方 SDK；
- 相册权限用于显示照片并让你逐张标记；
- 删除由 iOS 系统确认弹窗完成，进「最近删除」30 天可恢复；
- 网络只在照片因 iCloud「优化储存空间」不在本地时，由系统 Photos 框架向 Apple 请求；
- 本地保存的只有「已处理照片的系统本地标识符」和你的偏好设置，可在设置里一键清除，卸载即删。

如果后面真接了崩溃诊断（比如 MetricKit），要回来改这一页，并同步更新 `PrivacyInfo.xcprivacy`。
