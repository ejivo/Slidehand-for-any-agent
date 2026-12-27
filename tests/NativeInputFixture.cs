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
            form.MouseWheel += (sender, e) => status.WriteLine("wheel=" + e.Delta);
            entry.MouseWheel += (sender, e) => status.WriteLine("wheel=" + e.Delta);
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
