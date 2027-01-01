using System;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

public static class AcuDesktopInput
{
    [StructLayout(LayoutKind.Sequential)]
    private struct Point { public int X, Y; }
    [StructLayout(LayoutKind.Sequential)]
    private struct Rect { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)]
    private struct Mouse { public int X, Y; public uint Data, Flags, Time; public UIntPtr Extra; }
    [StructLayout(LayoutKind.Sequential)]
    private struct Input { public uint Type; public Mouse Mouse; }

    [DllImport("user32.dll")] private static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] private static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr window, out uint process);
    [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr window, out Rect rectangle);
    [DllImport("user32.dll")] private static extern IntPtr WindowFromPoint(Point point);
    [DllImport("user32.dll")] private static extern IntPtr GetAncestor(IntPtr window, uint flags);
    [DllImport("user32.dll")] private static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] private static extern bool GetCursorPos(out Point position);
    [DllImport("user32.dll")] private static extern uint SendInput(uint count, ref Input events, int size);
    [DllImport("user32.dll")] private static extern IntPtr OpenInputDesktop(uint flags, bool inherit, uint access);
    [DllImport("user32.dll")] private static extern bool CloseDesktop(IntPtr desktop);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern bool GetUserObjectInformation(IntPtr handle, int index, StringBuilder name, uint bytes, out uint needed);

    private static void CheckDesktop()
    {
        var desktop = OpenInputDesktop(0, false, 1);
        if (desktop == IntPtr.Zero) throw new InvalidOperationException("desktop_locked");
        try
        {
            var name = new StringBuilder(128);
            uint size;
            if (!GetUserObjectInformation(desktop, 2, name, 256, out size) ||
                !string.Equals(name.ToString(), "Default", StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException("desktop_locked");
        }
        finally { CloseDesktop(desktop); }
    }

    private static void Send(uint flags, int delta)
    {
        var input = new Input { Mouse = new Mouse { Flags = flags, Data = unchecked((uint)delta) } };
        if (SendInput(1, ref input, Marshal.SizeOf(typeof(Input))) != 1)
            throw new InvalidOperationException("input_blocked");
    }

    public static void Perform(string action, long windowId, uint ownerPid, int[] bounds,
        int x, int y, int dx, int dy, uint down, uint up, int count, string sessionDirectory,
        int overlayPid, string observationFile, DateTime observationStamp, DateTime sessionStamp,
        bool batchLockHeld = false, long previousAction = 0)
    {
        var previousDpi = SetThreadDpiAwarenessContext(new IntPtr(-4));
        if (previousDpi == IntPtr.Zero) throw new InvalidOperationException("dpi_unavailable");
        try
        {
            var window = new IntPtr(windowId);
            var target = new Point { X = x, Y = y };
            var session = Path.Combine(sessionDirectory, "session.json");
            var lockPath = Path.Combine(Path.GetDirectoryName(sessionDirectory), "rust.lock");
            using (var commandLock = new FileStream(lockPath, FileMode.Open, FileAccess.ReadWrite, FileShare.ReadWrite))
            using (var overlay = Process.GetProcessById(overlayPid))
            {
                try { if (!batchLockHeld) commandLock.Lock(0, 1); }
                catch (IOException) { throw new InvalidOperationException("busy"); }
                // Standalone PowerShell releases the Rust lock between planning and dispatch.
                var stamp = Path.Combine(sessionDirectory, "last-action");
                if (!batchLockHeld && (File.Exists(stamp) ? long.Parse(File.ReadAllText(stamp)) : 0) != previousAction)
                    throw new InvalidOperationException("stale_observation");
                Action guard = delegate
                {
                    if (File.Exists(Path.Combine(sessionDirectory, "cancel")))
                        throw new InvalidOperationException("user_cancelled");
                    if (overlay.HasExited || !File.Exists(session) ||
                        File.Exists(Path.Combine(sessionDirectory, "stop")) ||
                        File.GetLastWriteTimeUtc(session) != sessionStamp)
                        throw new InvalidOperationException("no_active_session");
                    if (!File.Exists(observationFile) ||
                        File.GetLastWriteTimeUtc(observationFile) != observationStamp)
                        throw new InvalidOperationException("stale_observation");
                    CheckDesktop();
                    uint actualPid;
                    Rect rect;
                    GetWindowThreadProcessId(window, out actualPid);
                    if (actualPid != ownerPid || !GetWindowRect(window, out rect) ||
                        rect.Left != bounds[0] || rect.Top != bounds[1] ||
                        rect.Right - rect.Left != bounds[2] || rect.Bottom - rect.Top != bounds[3])
                        throw new InvalidOperationException("stale_observation");
                    if (GetForegroundWindow() != window)
                        throw new InvalidOperationException("activation_failed");
                    if (GetAncestor(WindowFromPoint(target), 2) != window)
                        throw new InvalidOperationException("point_obstructed");
                };
                guard();
                Point start;
                if (!GetCursorPos(out start)) throw new InvalidOperationException("cursor_unavailable");
                double distance = Math.Sqrt(Math.Pow(x - start.X, 2) + Math.Pow(y - start.Y, 2));
                if (distance > 0)
                {
                    double duration = Math.Min(100, Math.Max(18, distance * 0.08));
                    var motion = Stopwatch.StartNew();
                    while (true)
                    {
                        guard();
                        double t = Math.Min(1, motion.Elapsed.TotalMilliseconds / duration);
                        double progress = t * t * (3 - 2 * t);
                        if (!SetCursorPos(start.X + (int)Math.Round((x - start.X) * progress),
                            start.Y + (int)Math.Round((y - start.Y) * progress)))
                            throw new InvalidOperationException("input_blocked");
                        if (t >= 1) break;
                        Thread.Sleep(6);
                    }
                }
                Point actual;
                Action confirm = delegate
                {
                    guard();
                    if (!GetCursorPos(out actual) || actual.X != x || actual.Y != y)
                        throw new InvalidOperationException("cursor_moved");
                };
                if (action == "click")
                {
                    for (int i = 0; i < count; i++)
                    {
                        if (i > 0) Thread.Sleep(60);
                        confirm();
                        Send(down, 0);
                        try { Thread.Sleep(50); }
                        finally { Send(up, 0); }
                    }
                }
                else
                {
                    int steps = Math.Max(Math.Abs(dx), Math.Abs(dy));
                    for (int i = 0; i < steps; i++)
                    {
                        if (i > 0) Thread.Sleep(18);
                        confirm();
                        if (i < Math.Abs(dy)) Send(0x0800, -Math.Sign(dy) * 120);
                        if (i < Math.Abs(dx)) Send(0x1000, Math.Sign(dx) * 120);
                    }
                }
                if (!batchLockHeld)
                {
                    long tick = Stopwatch.GetTimestamp();
                    File.WriteAllText(stamp, tick.ToString(System.Globalization.CultureInfo.InvariantCulture));
                    if (action == "click" && down == 2 && count == 1)
                        File.WriteAllText(Path.Combine(sessionDirectory, "last-click"),
                            String.Format(System.Globalization.CultureInfo.InvariantCulture,
                                "[{0},{1},{2},{3}]", tick, windowId, x, y));
                }
            }
        }
        finally { SetThreadDpiAwarenessContext(previousDpi); }
    }
}
