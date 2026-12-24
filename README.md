# QwenPaw iOS

**简体中文** | [English](README.en.md)

QwenPaw 的第三方 iPhone 客户端，直接连接你自己部署的 QwenPaw 服务器。SwiftUI 原生实现，不内嵌网页。

> 非官方项目。按 QwenPaw 2.3.1 的后端接口开发，其他版本未测试。界面目前只有简体中文。

## 截图

| 侧边栏 | 聊天 | 工具调用 | 审批 |
|---|---|---|---|
| ![侧边栏](docs/screenshots/sidebar.png) | ![聊天](docs/screenshots/chat.png) | ![工具调用](docs/screenshots/tools.png) | ![审批](docs/screenshots/approval.png) |

| 选择模型 | 编辑定时任务 | 粘贴图片 | 浅色模式 |
|---|---|---|---|
| ![选择模型](docs/screenshots/models.png) | ![编辑定时任务](docs/screenshots/cron.png) | ![粘贴图片](docs/screenshots/paste.png) | ![浅色模式](docs/screenshots/light.png) |

截图来自本地模拟服务器，内容均为示例数据。

## 功能

- **聊天：** 流式输出，支持 Markdown、代码块、表格和思考过程；断线或切到后台后自动接回任务，不会重复发送消息。
- **选择复制：** 可以跨标题、列表和段落自由选择；点“选择文字”还能跨代码块和表格选择。
- **工具审批：** 在聊天中批准或拒绝，默认仅本次有效。
- **语音输入：** 录音后转成文字填入输入框，可以修改后再发送。默认由 QwenPaw 服务器转写，需要先在网页端的“语音转写”里开启；也可以在 App 的“设置 → 语音输入”里填自己的硅基流动 API Key 直连。
- **附件：** 拍照、从相册或文件选择，也可以把图片、视频和文件直接粘贴到输入框。
- **模型：** 在输入框旁切换模型和思考强度，按在线 / 本地分类，供应商可折叠。
- **会话：** 多智能体切换、搜索、分组、置顶、重命名、归档和删除。
- **设置：** 定时任务、技能、工具、MCP、运行参数和用量。
- **显示：** 深色模式、横屏和大字号。

## 安装

需要 iOS 26 或更高版本。

1. 从 [Releases](../../releases/latest) 下载未签名的 IPA。
2. 用你自己的证书或签名工具签名后安装。
3. 打开 App，填写服务器地址、用户名和密码。服务器必须使用证书有效的 HTTPS。

登录 Token 存在系统钥匙串里。如果提示“无法写入钥匙串”，多半是签名时没有带上应用标识权限，请换一种签名方式。

## 从源码构建

需要支持 iOS 26 SDK 的 Xcode，以及 [XcodeGen](https://github.com/yonaskolb/XcodeGen)。

```bash
brew install xcodegen
xcodegen generate
open QwenPaw.xcodeproj
```

真机运行时，在 Xcode 的 Signing & Capabilities 里选择你的 Team，并把 Bundle ID 改成自己的。

## 测试

单元测试：

```bash
xcodebuild test -project QwenPaw.xcodeproj -scheme QwenPaw -destination 'platform=iOS Simulator,name=iPhone 17 Pro Max'
```

界面测试使用本地模拟服务器，不需要真实服务器。先在一个终端里启动它：

```bash
python3 -I Tools/mock_server.py --cut 5
```

再在另一个终端运行，截图会保存到指定目录：

```bash
Tools/build-uitests.sh && Tools/uitest.sh /tmp/qwenpaw-shots
```

也可以用 Debug 版手动连接模拟服务器：地址 `http://127.0.0.1:8099`，账号 `tester`，密码 `tester-pass`。

## 代码结构

| 目录 | 内容 |
|---|---|
| `App/Core` | 偏好设置、钥匙串和 JSON |
| `App/Networking` | API 请求、SSE 解析、流式事件归并 |
| `App/Models` | 会话与消息模型、Markdown 解析 |
| `App/State` | 登录、会话列表与审批、单个会话的状态 |
| `App/Views` | 界面 |
| `Tests`、`UITests` | 单元测试和界面测试 |
| `Tools` | 模拟服务器与构建脚本 |

修改代码时请保持这几条约定：

- 断线后只查询状态、接回任务或重读历史，不自动重发用户消息。
- 保存运行参数前重新读取完整 JSON，只改目标字段。
- 审批始终显式传 `scope`，默认为 `once`。

第三方依赖只有 [swift-markdown](https://github.com/swiftlang/swift-markdown)。

## 许可证

[MIT](LICENSE)。可以自由使用、修改和分发，包括商用，只需保留版权声明和许可声明。
