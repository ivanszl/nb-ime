// NB 输入法：按住快捷键（默认右 Option）说话，松开后在已核验的本地输入框插入文字。
// 识别跑在局域网 ITX 上的 CapsWriter 服务端（见 server/README.md），各部分：
//   AppController 主控 · Hotkey 热键 · Audio 录音 · Paster 文本投递 · Network 隧道与 WebSocket
//   Capsule 录音提示 · MenuBar 菜单栏 · SettingsWindow 设置 · Onboarding 首次引导 · Glyph 图标

import Cocoa
import ServiceManagement

if CommandLine.arguments.contains("--enable-login-item") {
    AppController.setLoginItem(true)
    exit(SMAppService.mainApp.status == .enabled ? 0 : 1)
}

if CommandLine.arguments.contains("--microphone-worker") { MicrophoneWorker.run() }

let app = NSApplication.shared
#if NBIME_EDITOR_CHECK
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--check-empty-editor" {
    app.setActivationPolicy(.prohibited)
    exit(EditorProbe.run(CommandLine.arguments[2]))
}
#endif
if CommandLine.arguments.contains("--mic-test") {
    MicrophoneProbe.run()
    app.run()
    exit(0)
}
let controller = AppController()
app.delegate = controller
app.setActivationPolicy(CommandLine.arguments.contains("--test-file") ? .prohibited : .accessory)
app.run()
