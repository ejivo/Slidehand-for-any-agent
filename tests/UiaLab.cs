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
            string chain = Environment.GetEnvironmentVariable("SLIDEHAND_CHAIN");
            if (!String.IsNullOrEmpty(chain)) {
                var open = new Button {Text="Open", Left=10, Top=20};
                var next = new Button {Text="Next", Left=110, Top=20, Enabled=chain=="ready"};
                var finish = new Button {Text="Finish", Left=210, Top=20};
                form.Controls.AddRange(new Control[]{open,next});
                var delay = new Timer { Interval=350 };
                var log = Path.Combine(home,"received");
                if (chain=="soak") {
                    int count=0;
                    open.Click+=delegate {
                        File.AppendAllText(log,(++count)+"\n");
                        open.Text=count%2==1?"Again":"Open";
                    };
                }
                if (chain=="editor") {
                    var box=new TextBox {AccessibleName="Address",Left=40,Top=100,Width=400};
                    form.Controls.Add(box);
                    var sw=System.Diagnostics.Stopwatch.StartNew();
                    var times=Path.Combine(home,"times");
                    box.MouseUp+=delegate {File.AppendAllText(times,sw.ElapsedMilliseconds+"\n");};
                    box.TextChanged+=delegate {if (box.Text.Length==1) File.AppendAllText(times,sw.ElapsedMilliseconds+"\n");};
                    box.KeyDown+=(sender,args)=>{
                        if(args.KeyCode!=Keys.Enter || box.Text!="example.test")return;
                        File.AppendAllText(times,sw.ElapsedMilliseconds+"\n");
                        delay.Interval=1350;
                        delay.Start();
                        args.SuppressKeyPress=true;
                    };
                    next.Click+=delegate {File.AppendAllText(times,sw.ElapsedMilliseconds+"\n");};
                }
                open.Click += delegate {
                    if (chain=="soak") return;
                    File.AppendAllText(log,"A");
                    delay.Start();
                };
                delay.Tick += delegate {
                    delay.Stop();
                    if (!next.Enabled) {
                        if (chain=="replace") {
                            next.Text="Retired";
                            var replacement=new Button {Text="Next",Left=300,Top=20};
                            replacement.Click+=delegate {File.AppendAllText(log,"B");form.Controls.Add(finish);};
                            form.Controls.Add(replacement);
                            return;
                        }
                        if (chain=="ambiguous") {
                            var other=new Button {Text="Next",Left=300,Top=20};
                            other.Click+=delegate {File.AppendAllText(log,"X");};
                            form.Controls.Add(other);
                        }
                        next.Enabled=true;
                        if (chain=="move" || chain=="cancel") { delay.Interval=450; delay.Start(); }
                    } else if (chain=="cancel") {
                        File.WriteAllText(Path.Combine(home,"rust-session","cancel"),"esc");
                    } else {next.Left+=30;}
                };
                next.Click += delegate {
                    File.AppendAllText(log,"B");
                    if (chain!="timeout") form.Controls.Add(finish);
                };
                finish.Click += delegate {File.AppendAllText(log,"C");finish.Text="Done";};
            }
            Button b = null;
            Panel nested = null;
            for (int i=0;String.IsNullOrEmpty(chain) && i<100;i++) {
                b = new Button { Text="LabButton"+i };
                int index = i;
                b.Click += (sender,args) => {
                    File.AppendAllText(Path.Combine(home,"received"),index + Environment.NewLine);
                    ((Button)sender).Text="Done"+index;
                };
                b.SetBounds(82*(i%10),34*(i/10),81,33);
                form.Controls.Add(b);
            }
            timer.Tick += delegate {
                if (!File.Exists(request)) return;
                string op;
                try { op = File.ReadAllText(request); }
                catch (IOException) { return; }
                switch (op) {
                    case "nest":
                        nested = new Panel {Width=120, Height=60};
                        nested.Controls.Add(new Button {Text="LabButton99"});
                        form.Controls.Add(nested);
                        nested.BringToFront();
                        break;
                    case "unnest": nested.Dispose(); break;
                    case "disable": b.Enabled=false; break;
                    case "duplicate": b.Text="LabButton98"; break;
                    case "reset": b.Text="LabButton99"; break;
                    case "enable": b.Enabled=true; break;
                    case "later":
                        var later=new Timer { Interval=260 };
                        later.Tick += delegate { later.Dispose(); b.Enabled=true; };
                        later.Start();
                        break;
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
