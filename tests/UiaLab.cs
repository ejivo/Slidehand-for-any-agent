using System;
using System.IO;
using System.Drawing;
using System.Windows.Forms;
using System.Runtime.InteropServices;

static class UiaLab {
    [DllImport("user32.dll")]
    static extern bool SetForegroundWindow(IntPtr window);

    [STAThread]
    static void Main() {
        var home = Environment.GetEnvironmentVariable("ACU_HOME");
        var request = Path.Combine(home, "request");
        using (var form = new Form { Text="Slidehand UIA Lab", TopMost=true,
            StartPosition=FormStartPosition.CenterScreen, ClientSize=new Size(820,340) })
        using (var timer = new Timer { Interval=30 }) {
            Button b = null;
            for (int i=0;i<100;i++) {
                b = new Button { Text="LabButton"+i };
                b.SetBounds(82*(i%10),34*(i/10),81,33);
                form.Controls.Add(b);
            }
            timer.Tick += delegate {
                if (!File.Exists(request)) return;
                string op;
                try { op = File.ReadAllText(request); }
                catch (IOException) { return; }
                switch (op) {
                    case "disable": b.Enabled=false; break;
                    case "enable": b.Enabled=true; break;
                    case "rename": b.Text="Changed"; break;
                    case "move": b.Text="LabButton99"; b.Left-=5; break;
                    case "remove": b.Dispose(); break;
                    case "restore":
                        b = new Button {Text="LabButton99"};
                        b.SetBounds(738,306,81,33);
                        form.Controls.Add(b);
                        break;
                    default: return;
                }
                File.Delete(request);
            };
            form.Shown += delegate {
                form.BeginInvoke(new Action(delegate {
                    form.Activate();
                    SetForegroundWindow(form.Handle);
                    File.WriteAllText(Path.Combine(home,"hwnd"),form.Handle.ToInt64().ToString());
                    timer.Start();
                }));
            };
            Application.Run(form);
        }
    }
}
