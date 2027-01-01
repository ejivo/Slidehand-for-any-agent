using System;
using System.Drawing;
using System.IO;
using System.Runtime.InteropServices;
using System.Windows.Forms;

internal static class NativeInputFixture
{
    [DllImport("user32.dll")]
    private static extern bool SetForegroundWindow(IntPtr window);
    [DllImport("user32.dll")]
    private static extern bool GetCursorPos(out Point point);
    [DllImport("user32.dll")]
    private static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    private static Point PhysicalCursor()
    {
        IntPtr prior = SetThreadDpiAwarenessContext(new IntPtr(-4));
        if (prior == IntPtr.Zero) throw new InvalidOperationException();
        try {
            Point p;
            if (!GetCursorPos(out p)) throw new InvalidOperationException();
            return p;
        } finally { SetThreadDpiAwarenessContext(prior); }
    }

    [STAThread]
    private static void Main(string[] args)
    {
        using (var form = new Form())
        using (var backing = new Form())
        using (var status = new StreamWriter(args[0], true) { AutoFlush = true })
        {
            form.Text = "ACU Input Test";
            // Avoid including animated desktop pixels through transparent resize margins.
            backing.FormBorderStyle = FormBorderStyle.None;
            backing.ShowInTaskbar = false;
            backing.TopMost = true;
            backing.Size = new Size(670,350);
            backing.StartPosition = FormStartPosition.CenterScreen;
            backing.Show();
            form.Owner=backing;
            form.StartPosition = FormStartPosition.CenterScreen;
            form.Size = new Size(620, 300);
            form.TopMost = true;
            var button = new Button { Text = "Verify", Size = new Size(225, 62), Location = new Point(175, 60) };
            var entry = new TextBox { Size = new Size(240, 25), Location = new Point(175, 145) };
            button.Click += (sender, e) => { status.WriteLine("click"); entry.Focus(); };
            if (args.Length > 1 && args[1] == "--slow-button")
            {
                var timer = new Timer { Interval = 850 };
                var elapsed = System.Diagnostics.Stopwatch.StartNew();
                button.Click += (sender, e) =>
                {
                    status.WriteLine("received=" + elapsed.ElapsedMilliseconds);
                    button.Enabled = false;
                    timer.Start();
                };
                timer.Tick += (sender, e) => { timer.Stop(); button.Enabled = true; };
                form.Disposed += (sender, e) => timer.Dispose();
            }
            form.MouseWheel += (sender, e) => status.WriteLine("wheel=" + e.Delta);
            entry.MouseWheel += (sender, e) => status.WriteLine("wheel=" + e.Delta);
            entry.TextChanged += (sender, e) => status.WriteLine("text=" + entry.Text);
            Point origin = Point.Empty;
            entry.MouseDown += (sender, e) => {
                origin = PhysicalCursor();
                status.WriteLine("entry-click");
            };
            entry.MouseUp += (sender, e) => {
                Point end = PhysicalCursor();
                status.WriteLine("drag=" + (end.X - origin.X));
            };
            form.Controls.Add(button);
            form.Controls.Add(entry);
            form.Shown += (sender, e) =>
            {
                form.BeginInvoke(new Action(() =>
                {
                    form.Activate();
                    SetForegroundWindow(form.Handle);
                    status.WriteLine("ready");
                }));
            };
            Application.Run(form);
        }
    }
}
