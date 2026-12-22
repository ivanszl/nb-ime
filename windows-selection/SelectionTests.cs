// 仅在独占的 Windows 测试桌面运行。SSH 端只对本测试创建的 WPF 文稿做往返。
using System;
using System.IO;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Threading;

static class SelectionTests {
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [StructLayout(LayoutKind.Sequential)] struct Pt { public int X, Y; }
    [DllImport("user32.dll")] static extern bool GetCursorPos(out Pt point);
    [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(Pt point);
    [DllImport("user32.dll")] static extern void mouse_event(uint flags, int x, int y, int data, UIntPtr extra);
    static void FocusFixture(Window window) {
        var handle = new WindowInteropHelper(window).Handle;
        var center = window.PointToScreen(new Point(120, 60));
        var pt = new Pt { X=(int)center.X, Y=(int)center.Y };
        Pt saved, actual;
        if (handle == IntPtr.Zero || WindowFromPoint(pt) != handle || !GetCursorPos(out saved) || !SetCursorPos(pt.X, pt.Y)) return;
        try {
            System.Threading.Thread.Sleep(80);
            if (GetCursorPos(out actual) && WindowFromPoint(actual) == handle) {
                mouse_event(2,0,0,0,UIntPtr.Zero);
                mouse_event(4,0,0,0,UIntPtr.Zero);
                System.Threading.Thread.Sleep(120);
            }
        } finally { SetCursorPos(saved.X, saved.Y); }
    }
    [STAThread]
    static int Main(string[] args) {
        Directory.SetCurrentDirectory(AppDomain.CurrentDomain.BaseDirectory);
        File.WriteAllText("boot","started");
        AppDomain.CurrentDomain.UnhandledException += (o,e) => File.WriteAllText("fault", e.ExceptionObject.GetType().Name);
        var window = new Window { Title = "NBIME synthetic selection", WindowStartupLocation = WindowStartupLocation.CenterScreen, Topmost = true, Width = 480, Height = 160 };
        var input = new TextBox { Text = "前🌈林晨下午三点见后", FontSize = 20 };
        window.Content = input;
        var timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(50) };
        var watch = System.Diagnostics.Stopwatch.StartNew();
        var server = Process.Start(Path.GetFullPath("NBSelection.exe"), "--serve");
        window.Closed += delegate { if (!server.HasExited) server.Kill(); server.Dispose(); };
        string last = "";
        bool tried = false;
        timer.Tick += delegate {
            if (watch.Elapsed.TotalSeconds > 65 || File.Exists("stop")) { window.Close(); return; }
            if (!File.Exists("cmd")) return;
            string cmd;
            try { cmd = File.ReadAllText("cmd"); } catch { return; }
            if (cmd == "" || cmd == last) return;
            if (new WindowInteropHelper(window).Handle != GetForegroundWindow()) {
                if (cmd == "start" && !tried) { tried = true; FocusFixture(window); }
                return;
            }
            last = cmd;
            if (cmd == "start") { window.Activate(); input.Focus(); input.Select(3, 7); }
            if (cmd == "empty") input.Select(3, 0);
            if (cmd == "again") input.Select(3, 7);
            if (cmd == "moved") input.Select(3, 1);
            if (cmd == "reset") input.Select(3, 7);
            if (cmd == "changed") { input.Text = "前🌈林晨下午三点见改"; input.Select(3, 7); }
            if (cmd == "verify") cmd = input.Text == "前🌈林辰下午五点见改" ? "pass" : "fail";
            File.WriteAllText("ready", window.IsActive && input.IsKeyboardFocused ? cmd : "unfocused");
        };
        timer.Start();
        File.WriteAllText("boot","tick");
        new Application().Run(window);
        return 0;
    }
}
