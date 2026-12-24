# QwenPaw iOS

[简体中文](README.md) | **English**

A third-party iPhone client for QwenPaw that connects directly to your own self-hosted server. Built natively in SwiftUI, with no embedded web page.

> Unofficial project. Built against the QwenPaw 2.3.1 backend API; other versions are untested. The interface is currently in Simplified Chinese only.

## Screenshots

| Sidebar | Chat | Tool calls | Approval |
|---|---|---|---|
| ![Sidebar](docs/screenshots/sidebar.png) | ![Chat](docs/screenshots/chat.png) | ![Tool calls](docs/screenshots/tools.png) | ![Approval](docs/screenshots/approval.png) |

| Model picker | Editing a scheduled task | Pasting an image | Light mode |
|---|---|---|---|
| ![Model picker](docs/screenshots/models.png) | ![Editing a scheduled task](docs/screenshots/cron.png) | ![Pasting an image](docs/screenshots/paste.png) | ![Light mode](docs/screenshots/light.png) |

Screenshots were taken against the local mock server and show sample data only.

## Features

- **Chat:** streaming replies with Markdown, code blocks, tables and reasoning. After a dropped connection or a trip to the background, the app reattaches to the running task without sending your message again.
- **Text selection:** select freely across headings, lists and paragraphs. The Select Text page also spans code blocks and tables.
- **Tool approval:** approve or deny in the chat. Approvals apply once by default.
- **Voice input:** record, transcribe into the message box, edit, then send. Your QwenPaw server does the transcription by default (enable Voice Transcription in the web console first), or add your own SiliconFlow API key in Settings → 语音输入 to connect directly.
- **Attachments:** take a photo, pick from Photos or Files, or paste images, videos and files straight into the message box.
- **Models:** switch model and thinking effort next to the message box. Models are split into online and local, with collapsible providers.
- **Conversations:** switch between agents, search, group, pin, rename, archive and delete.
- **Settings:** scheduled tasks, skills, tools, MCP, runtime parameters and usage.
- **Display:** dark mode, landscape and large text sizes.

## Install

Requires iOS 26 or later.

1. Download the unsigned IPA from [Releases](../../releases/latest).
2. Sign it with your own certificate or signing tool, then install it.
3. Open the app and enter your server address, username and password. The server must use HTTPS with a valid certificate.

The login token is stored in the system keychain. If you see “无法写入钥匙串” (cannot write to keychain), the signature is most likely missing the application identifier entitlement; try another signing method.

## Build from source

Requires an Xcode version with the iOS 26 SDK, and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
brew install xcodegen
xcodegen generate
open QwenPaw.xcodeproj
```

To run on a device, choose your Team under Signing & Capabilities in Xcode and change the bundle ID to your own.

## Tests

Unit tests:

```bash
xcodebuild test -project QwenPaw.xcodeproj -scheme QwenPaw -destination 'platform=iOS Simulator,name=iPhone 17 Pro Max'
```

UI tests run against a local mock server, so no real server is needed. Start it in one terminal:

```bash
python3 -I Tools/mock_server.py --cut 5
```

Then run the tests in another. Screenshots are saved to the directory you pass:

```bash
Tools/build-uitests.sh && Tools/uitest.sh /tmp/qwenpaw-shots
```

You can also connect a Debug build to the mock server by hand: address `http://127.0.0.1:8099`, username `tester`, password `tester-pass`.

## Code layout

| Directory | Contents |
|---|---|
| `App/Core` | Preferences, keychain and JSON |
| `App/Networking` | API requests, SSE parsing, merging of streamed events |
| `App/Models` | Conversation and message models, Markdown parsing |
| `App/State` | Login, conversation list and approvals, per-conversation state |
| `App/Views` | Interface |
| `Tests`, `UITests` | Unit tests and UI tests |
| `Tools` | Mock server and build scripts |

Please keep these rules when changing the code:

- After a disconnect, only query status, reattach to the task or reread history. Never resend a user message automatically.
- Before saving runtime parameters, reread the full JSON and change only the target field.
- Always send `scope` explicitly for approvals, with `once` as the default.

The only third-party dependency is [swift-markdown](https://github.com/swiftlang/swift-markdown).

## License

[MIT](LICENSE). You may use, modify and distribute the code freely, including commercially, as long as you keep the copyright and license notice.
