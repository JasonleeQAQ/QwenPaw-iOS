# QwenPaw iOS

连接自有 QwenPaw 服务器的 iPhone 客户端。SwiftUI 原生实现，iOS 26 起，Swift 6 严格并发。

## 运行

```bash
xcodegen generate
open QwenPaw.xcodeproj
```

真机运行：在 Xcode 的 Signing & Capabilities 里选择 Team。Token 存 Keychain，仓库中没有任何密码。

## 结构

| 目录 | 内容 |
|---|---|
| `App/Networking` | `APIClient`（actor）、SSE 解析、`TurnReducer`（事件归并） |
| `App/Models` | 会话与消息模型、Markdown 解析、界面条目生成 |
| `App/State` | `AppModel` 登录、`Workspace` 列表与审批、`Conversation` 单会话状态机 |
| `App/Views` | 界面 |
| `Tools/mock_server.py` | 本地模拟服务器，场景见文件头 |

## 约定

- 断线后只查询状态、接回或重读历史，任何路径都不会自动重发用户消息。
- 运行参数保存前重新读取完整 JSON，只改目标字段，提交后逐字段核对。
- 审批默认显式传 `scope: once`。

## 测试

```bash
python3 -I Tools/mock_server.py --cut 5   # 登录地址填 http://127.0.0.1:8099（仅 Debug 构建允许）
xcodebuild test -project QwenPaw.xcodeproj -scheme QwenPaw -destination 'platform=iOS Simulator,name=iPhone 17 Pro Max'
```
