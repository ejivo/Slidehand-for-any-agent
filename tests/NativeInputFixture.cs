using System;
using System.Drawing;
using System.IO;
using System.Runtime.InteropServices;
using System.Windows.Forms;

internal static class NativeInputFixture
{
    [DllImport("user32.dll")]
    private static extern bool SetForegroundWindow(IntPtr window);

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
            if (args.Length > 1 && args[1] == "--desktop")
            {
                var confirm = new Button {Text="Confirm", Size=new Size(142,40), Location=new Point(210,202)};
                confirm.Click += (sender,e) => status.WriteLine("confirmed");
                form.Controls.Add(confirm);
                entry.MouseWheel += (sender, e) => button.Text = "Found";
                form.MouseWheel += (sender, e) => button.Text = "Found";
                entry.MouseDown += (sender, e) => status.WriteLine("button=" + e.Button + ",mod=" + Control.ModifierKeys);
                entry.KeyDown += (sender, e) => status.WriteLine("key=" + e.KeyCode + ",mod=" + e.Modifiers);
                var press = new System.Diagnostics.Stopwatch();
                int startX = 0;
                entry.MouseDown += (sender,e) => {startX=e.X;press.Restart();};
                entry.MouseUp += (sender,e) => status.WriteLine("delta=" + (e.X-startX) + ",elapsed=" + press.ElapsedMilliseconds);
                entry.MouseUp += (sender,e) => {
                    if (e.X-startX < 25) return;
                    var next = new Form { Text="Slidehand second window", Size=new Size(500,260), TopMost=true, StartPosition=FormStartPosition.CenterScreen };
                    next.Controls.Add(new Button {Text="Second", Size=new Size(160,40), Location=new Point(140,92)});
                    next.Show();
                };
            }
            entry.TextChanged += (sender, e) => status.WriteLine("text=" + entry.Text);
            entry.MouseDown += (sender, e) => status.WriteLine("entry-click");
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
