# RustDesk 选区助手

Mac 负责听写键、录音、改稿、预览和确认。Windows 助手在当前用户会话里运行，不显示界面，不访问剪贴板，不安装键鼠钩子，也不监听网络端口。Mac 通过已有的 SSH 主机校验和登录身份连接同一用户的助手。

## 使用

1. 在已绑定的 RustDesk Windows 会话里选中文字，按住听写键。Mac 出现「你想怎么改？」并展示所选原文后再说修改要求。
2. 松开预览，继续按住可以追改。短按听写键或按回车提交，Esc 取消。改稿通过 Windows 的 Unicode 文字输入一次发出，不模拟回车，不重试未确认的投递。
3. 正常情况下，空选区继续普通听写。未绑定设备、尚未连上助手、没有可读取文本接口的控件会沿用原有输入路径。若显示普通收音界面，请勿口述修改指令。已经开始查询但校验失败时会停止本轮。

## 支持范围

- 使用 Windows UI Automation 的单个可编辑文本选区。密码框、多选区、只读内容或超过 32768 个 UTF-16 单元的文稿会被拒绝。只传回所选片段，辅助核对用的窗口、文稿和位置快照只留在 Windows 进程内，下一次读取、断线、提交或五分钟到期后失效。
- 确认时复核窗口、输入控件、正文、选区位置和内容。仅接受不含控制符的单行改稿，不能保证管理员权限窗口、终端、自绘控件或禁用辅助功能的应用可用。
- 明确字面替换在 Mac 上处理。改写沿用 NB 已配置的自托管 Q4，选区和口述指令按原策略发送给模型。

## 安装和撤销

Windows 11 x64，在当前用户登录后运行 `install.ps1`，由系统 .NET Framework 编译，或使用同目录的已构建 NBSelection.exe。安装到当前用户 LocalAppData，创建一个登录启动快捷方式。启动时的临时任务仅用一次，不创建常驻服务。若系统默认禁用脚本，核验安装包后可使用 `powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\install.ps1`，仅作用于该进程。卸载时先退出 Mac 助手连接，再加 `-Uninstall` 参数执行同一脚本。

在 Mac 的 `~/Library/Application Support/NBIME/remote-selection.json` 中显式绑定一台已授权设备。将示例中的三个值换成自己的 RustDesk 连接 ID（不能用显示别名）、已核验主机公钥的 SSH 别名或 `user@host`、Windows 计算机名（与 `hostname` 输出一致）。

```json
{
  "peer": "123456789",
  "host": "my-windows-pc",
  "machine": "WORKSTATION"
}
```

SSH 需要能以 Windows 桌面当前登录的账号非交互登录，使用 Windows 默认的 cmd shell。无需新增公网端口。启动助手后，在 Mac 终端运行下面的命令，确认输出为 `READY WORKSTATION`（名称以实际机器为准）。

```sh
chmod 600 "$HOME/Library/Application Support/NBIME/remote-selection.json"
ssh -T -o BatchMode=yes -o StrictHostKeyChecking=yes my-windows-pc '"%LOCALAPPDATA%\NBIME-Selection\NBSelection.exe" --relay' </dev/null
```

重启 NB，确认「通用」里的「语音编辑选区」已开启，再切回 RustDesk。删除绑定文件并重启 NB 可停用远程编辑。

## 回归

在独占且已解锁的 Windows 测试桌面，用该桌面的同一用户通过 SSH 进入全新临时目录。先运行 `build.ps1` 和 `build.ps1 -Test`，再运行 `python -IB test.py`。测试会创建一次性任务，启动独立 WPF 测试文稿和助手，需要时只点击测试窗口以取得焦点。测试逐次确认前台，检查空选区、位置和正文变化、禁止换行、重复确认及最终文稿。结束后删除自己的临时目录。不要在日常工作桌面运行此测试。

另需在 Mac 通过 SSH 直接运行已安装的 `NBSelection.exe --relay`。读到 `READY 计算机名` 后，保持输入流打开，发送一行 `CHECK none`，应在 1.5 秒内收到 `STALE`。仅验证启动握手或在 Windows 本机用子进程管道测试无法发现 SSH 标准输入阻塞。
