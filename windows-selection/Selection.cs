// NB 输入法可选的 Windows 选区适配器。无 UI、无全局钩子、无剪贴板访问。
// 仅响应 SSH 会话中的读选区和确认请求。UI Automation 必须在交互用户会话调用。
using System;
using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Linq;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text;
using System.Threading;
using System.Windows.Automation;
using System.Windows.Automation.Text;
using Microsoft.Win32.SafeHandles;

sealed class Selection {
    [StructLayout(LayoutKind.Sequential)]
    struct Gui {
        public int Size, Flags;
        public IntPtr Active, Focus, Capture, Menu, Move, Caret;
        public int Left, Top, Right, Bottom;
    }
    [StructLayout(LayoutKind.Explicit, Size = 40)]
    struct Input {
        [FieldOffset(0)] public uint Type;
        [FieldOffset(10)] public ushort Scan;
        [FieldOffset(12)] public uint Flags;
    }
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern bool GetGUIThreadInfo(uint thread, ref Gui info);
    [DllImport("user32.dll")] static extern short GetAsyncKeyState(int key);
    [DllImport("user32.dll")] static extern uint SendInput(uint count, Input[] data, int size);

    Gui window;
    int[] element;
    int process;
    string document, prefix;
    public string Text { get; private set; }
    readonly Stopwatch age = Stopwatch.StartNew();

    static Gui Focus() {
        var gui = new Gui { Size = Marshal.SizeOf(typeof(Gui)) };
        if (!GetGUIThreadInfo(0, ref gui) || gui.Active == IntPtr.Zero || gui.Focus == IntPtr.Zero ||
            gui.Menu != IntPtr.Zero || gui.Move != IntPtr.Zero || gui.Active != GetForegroundWindow())
            throw new InvalidOperationException();
        return gui;
    }
    bool StillFocused() {
        var current = Focus();
        return current.Active == window.Active && current.Focus == window.Focus;
    }

    // 无选区时不读正文。校验正文和位置所需的快照永远留在 Windows 内存。
    public static Selection Capture() {
        var gui = Focus();
        var e = AutomationElement.FocusedElement;
        if (e == null || !e.Current.IsEnabled || e.Current.IsPassword) throw new InvalidOperationException();
        object raw;
        if (!e.TryGetCurrentPattern(TextPattern.Pattern, out raw)) return null;
        var pattern = (TextPattern)raw;
        var ranges = pattern.GetSelection();
        if (ranges == null || ranges.Length == 0) return null;
        if (ranges.Length != 1) throw new InvalidOperationException();
        var range = ranges[0];
        if (range.CompareEndpoints(TextPatternRangeEndpoint.Start, range, TextPatternRangeEndpoint.End) == 0) return null;
        var readOnly = range.GetAttributeValue(TextPattern.IsReadOnlyAttribute);
        if (!(readOnly is bool) || (bool)readOnly) throw new InvalidOperationException();
        var sel = new Selection { window = gui, element = e.GetRuntimeId(), process = e.Current.ProcessId };
        if (sel.element == null || sel.element.Length == 0) throw new InvalidOperationException();
        sel.Text = range.GetText(6001);
        if (String.IsNullOrWhiteSpace(sel.Text) || sel.Text.Length > 6000) throw new InvalidOperationException();
        var all = pattern.DocumentRange;
        sel.document = all.GetText(32769);
        if (sel.document == null || sel.document.Length > 32768) throw new InvalidOperationException();
        var before = all.Clone();
        before.MoveEndpointByRange(TextPatternRangeEndpoint.End, range, TextPatternRangeEndpoint.Start);
        sel.prefix = before.GetText(32769);
        if (sel.prefix == null || !sel.document.StartsWith(sel.prefix + sel.Text, StringComparison.Ordinal)
            || !sel.StillFocused()) throw new InvalidOperationException();
        return sel;
    }

    bool Same(Selection other) {
        return other != null && other.window.Active == window.Active && other.window.Focus == window.Focus &&
            other.process == process && element.SequenceEqual(other.element) && other.document == document &&
            other.prefix == prefix && other.Text == Text;
    }
    public bool Current() { return age.Elapsed.TotalMinutes < 5 && Same(Capture()); }

    public string Apply(string text, Func<bool> connected) {
        if (String.IsNullOrWhiteSpace(text) || text.Length > 6000 || text == Text ||
            text.Any(c => Char.IsControl(c) || c == 0x2028 || c == 0x2029)) return "STALE";
        // 只发一次 Unicode 文字负载，禁止换行、制表等控制字符，绝不合成回车。
        var events = new Input[text.Length * 2];
        for (int i = 0; i < text.Length; i++) {
            events[2*i] = new Input { Type=1, Scan=text[i], Flags=4 };
            events[2*i+1] = new Input { Type=1, Scan=text[i], Flags=6 };
        }
        var elapsed = Stopwatch.StartNew();
        if (!Current() || !connected() || elapsed.ElapsedMilliseconds > 800 ||
            new[]{16,17,18,91,92}.Any(k => GetAsyncKeyState(k) < 0) || !StillFocused()) return "STALE";
        uint n = SendInput((uint)events.Length, events, Marshal.SizeOf(typeof(Input)));
        return n == events.Length ? "POSTED" : n == 0 ? "STALE" : "UNCERTAIN";
    }
}

static class SelectionBridge {
    const string Name = "NBIME.Selection.1";
    static readonly UTF8Encoding Utf8 = new UTF8Encoding(false, true);
    static readonly string PathToSelf = Assembly.GetExecutingAssembly().Location;
    [DllImport("kernel32.dll")] static extern IntPtr GetStdHandle(int handle);
    [DllImport("kernel32.dll")] static extern bool GetNamedPipeServerProcessId(IntPtr pipe, out uint pid);
    [DllImport("kernel32.dll")] static extern bool GetNamedPipeClientSessionId(IntPtr pipe, out uint session);
    [StructLayout(LayoutKind.Sequential)]
    struct SecurityAttributes {
        public int Size;
        public IntPtr Descriptor;
        public int Inherit;
    }
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern SafePipeHandle CreateNamedPipe(string name, uint access, uint mode, uint instances,
        uint output, uint input, uint timeout, ref SecurityAttributes attributes);
    [DllImport("kernel32.dll")] static extern IntPtr OpenProcess(uint access, bool inherit, uint pid);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    static extern bool QueryFullProcessImageName(IntPtr process, uint flags, StringBuilder name, ref int length);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr process);

    static bool TrustedServer(PipeStream pipe) {
        uint pid;
        var handle = pipe.SafePipeHandle.DangerousGetHandle();
        if (!GetNamedPipeServerProcessId(handle, out pid)) return false;
        var other = OpenProcess(0x1000 /* PROCESS_QUERY_LIMITED_INFORMATION */, false, pid);
        if (other == IntPtr.Zero) return false;
        try {
            var name = new StringBuilder(1024);
            int length = name.Capacity;
            return QueryFullProcessImageName(other, 0, name, ref length) &&
                String.Equals(name.ToString(), PathToSelf, StringComparison.OrdinalIgnoreCase);
        } finally { CloseHandle(other); }
    }
    static void Write(Stream stream, string value) {
        var bytes = Encoding.ASCII.GetBytes(value + "\n");
        stream.Write(bytes, 0, bytes.Length);
        stream.Flush();
    }
    static string Read(Stream stream) {
        var line = new StringBuilder();
        while (line.Length < 32768) {
            int b = stream.ReadByte();
            if (b < 0) throw new EndOfStreamException();
            if (b == 10) return line.ToString();
            if (b != 13) line.Append((char)b);
        }
        throw new InvalidDataException();
    }

    static int Relay() {
        using (var p = new NamedPipeClientStream(".", Name, PipeDirection.InOut, PipeOptions.None,
                                                  TokenImpersonationLevel.Identification)) {
            p.Connect(1200);
            if (!TrustedServer(p)) return 2;
            // Windows OpenSSH 重定向的标准输入在 ConsoleStream 上可能一直等不到首行。
            // 直接读取 SSH 传入的管道，句柄所有权仍属于宿主。
            using (var input = new FileStream(new SafeFileHandle(GetStdHandle(-10), false), FileAccess.Read, 4096, false))
            using (var reader = new BufferedStream(p))
            using (var output = Console.OpenStandardOutput()) {
                Write(output, Read(reader));
                for (;;) {
                    Write(p, Read(input));
                    Write(output, Read(reader));
                }
            }
        }
    }
    static void Serve(NamedPipeServerStream pipe) {
        using (pipe) {
            try {
                // 管道 ACL 限定本机当前用户。只接收来自 Windows SSH 服务会话的请求。
                uint session;
                var handle = pipe.SafePipeHandle.DangerousGetHandle();
                if (!GetNamedPipeClientSessionId(handle, out session) || session != 0) return;
                Write(pipe, "READY " + Environment.MachineName);
                using (var input = new BufferedStream(pipe)) {
                    Selection selected = null;
                    string id = null;
                    object gate = new object();
                    using (var expiry = new Timer(_ => { lock (gate) { selected = null; } }, null, -1, -1)) {
                        for (;;) {
                            var fields = Read(input).Split(' ');
                            string reply = "STALE";
                            try {
                                lock (gate) {
                                    if (fields.Length == 2 && fields[0] == "GET") {
                                        selected = null;
                                        id = fields[1];
                                        selected = Selection.Capture();
                                        expiry.Change(300000, -1);
                                        reply = selected == null ? "EMPTY" : "TEXT " + Convert.ToBase64String(Utf8.GetBytes(selected.Text));
                                    } else if (fields.Length >= 2 && id == fields[1] && selected != null) {
                                        if (fields.Length == 2 && fields[0] == "CHECK" && selected.Current()) reply = "SAME";
                                        else {
                                            var original = selected;
                                            selected = null;
                                            if (fields.Length == 3 && fields[0] == "SET")
                                                reply = original.Apply(Utf8.GetString(Convert.FromBase64String(fields[2])), () => pipe.IsConnected);
                                        }
                                    }
                                }
                            } catch (Exception) { selected = null; reply = "STALE"; }
                            Write(pipe, reply);
                        }
                    }
                }
            } catch (Exception) { /* SSH 已断开，不保留快照。 */ }
        }
    }

    // .NET Framework 的常规构造器无法指定 PIPE_REJECT_REMOTE_CLIENTS。
    static NamedPipeServerStream LocalPipe(PipeSecurity acl) {
        var pinned = GCHandle.Alloc(acl.GetSecurityDescriptorBinaryForm(), GCHandleType.Pinned);
        try {
            var attributes = new SecurityAttributes {
                Size = Marshal.SizeOf(typeof(SecurityAttributes)), Descriptor = pinned.AddrOfPinnedObject()
            };
            var handle = CreateNamedPipe(@"\\.\pipe\" + Name, 3 /* DUPLEX */, 8 /* REJECT_REMOTE_CLIENTS */,
                4, 32768, 32768, 0, ref attributes);
            if (handle.IsInvalid) { handle.Dispose(); throw new IOException(); }
            try { return new NamedPipeServerStream(PipeDirection.InOut, false, false, handle); }
            catch { handle.Dispose(); throw; }
        } finally { pinned.Free(); }
    }
    static void Listen() {
        var acl = new PipeSecurity();
        acl.AddAccessRule(new PipeAccessRule(WindowsIdentity.GetCurrent().User,
            PipeAccessRights.FullControl, AccessControlType.Allow));
        for (;;) {
            try {
                var pipe = LocalPipe(acl);
                try { pipe.WaitForConnection(); }
                catch { pipe.Dispose(); throw; }
                ThreadPool.QueueUserWorkItem(_ => Serve(pipe));
            } catch (IOException) { Thread.Sleep(500); }
        }
    }
    [MTAThread]
    public static int Main(string[] args) {
        try {
            if (args.Length == 1 && args[0] == "--relay") return Relay();
            if (args.Length != 1 || args[0] != "--serve" || !Environment.UserInteractive) return 1;
            bool first;
            using (var mutex = new Mutex(true, @"Local\NBIME.Selection.1", out first)) {
                if (!first) return 0;
                Listen();
            }
        } catch (EndOfStreamException) { return 0; }
          catch (Exception) { return 2; }
        return 0;
    }
}
