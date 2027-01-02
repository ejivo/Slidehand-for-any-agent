using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Security.Principal;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Forms.Integration;
using System.Windows.Media;
using System.Windows.Threading;
using Microsoft.Win32;

namespace WindowBench;

public partial class Bench : Window
{
    readonly DispatcherTimer timer = new();
    readonly Queue<object> events = new();
    readonly bool elevated = new WindowsPrincipal(WindowsIdentity.GetCurrent()).IsInRole(WindowsBuiltInRole.Administrator);
    int seed = Random.Shared.Next(), round, hits;
    Item[] items = [];
    bool paused, updating;
    readonly SolidColorBrush backing = new(Colors.White);
    [STAThread]
    public static int Main(string[] args)
    {
        if (args.Contains("--self-test")) return Test.Run();
        if (args.Length > 0 && args[0] == "--admin" &&
            (args.Length != 8 || WindowsIdentity.GetCurrent().User?.Value != args[1])) return 2;
        try { return new Application().Run(new Bench(args)); }
        catch (Exception ex) when (ex is ArgumentException or FormatException or OverflowException) { return 2; }
    }

    public Bench(string[] args)
    {
        InitializeComponent();
        backing.Opacity = OpacityLevel.Value;
        OpacityLevel.ValueChanged += (_,_) => backing.Opacity = OpacityLevel.Value;
        Engine.ItemsSource = Scene.Engines;
        LanguageMode.ItemsSource = Scene.Languages;
        Change.ItemsSource = Scene.Changes;
        Engine.SelectedIndex = 3;
        LanguageMode.SelectedIndex = Change.SelectedIndex = 0;
        if (args.Length == 8 && args[0] == "--admin")
        {
            seed = int.Parse(args[2]);
            Level.Value = int.Parse(args[3]);
            Engine.SelectedIndex = int.Parse(args[4]);
            LanguageMode.SelectedIndex = int.Parse(args[5]);
            Change.SelectedIndex = int.Parse(args[6]);
            round = int.Parse(args[7]);
        }
        Access.Text = (elevated ? "管理员" : "标准用户") + "   PID " + Environment.ProcessId;
        if (args.Length == 2 && args[0] == "--visual-test" && File.Exists(args[1]))
        {
            seed = 72;
            Engine.SelectedIndex = 2;
            LanguageMode.SelectedIndex = 3;
            Change.SelectedIndex = 1;
            Level.Value = 2;
            OpacityLevel.Value = 0.35;
            Loaded += (_,_) => Play(Path.GetFullPath(args[1]));
        }
        Admin.IsEnabled = !elevated;
        SetupColors(args);
        Loaded += async (_,_) => await StartEndpoint();
        Closed += async (_,_) => { if (endpoint != null) await endpoint.DisposeAsync(); };
        foreach (var selector in new[]{ Engine, LanguageMode, Change })
            selector.SelectionChanged += (_,_) => ResetScene();
        Level.ValueChanged += (_,_) => ResetScene();
        Period.ValueChanged += (_,_) => SetPeriod();
        SetPeriod();
        Auto.Checked += (_,_) => timer.Start();
        Auto.Unchecked += (_,_) => timer.Stop();
        timer.Tick += Advance;
        Viewport.SizeChanged += (_,_) => Board.Columns = Math.Clamp((int)(Viewport.ActualWidth/175), 2, 8);
        Video.MediaEnded += (_,_) => { Video.Position = TimeSpan.Zero; Video.Play(); };
        Video.MediaFailed += (_,e) => { ClearVideo(null,null); Status.Text = "视频播放失败  " + e.ErrorException.Message; };
        Video.MediaOpened += (_,_) => Status.Text = $"视频已加载  {Video.NaturalVideoWidth} × {Video.NaturalVideoHeight}";
        Closed += (_,_) => { timer.Stop(); Video.Close(); DisposeHosts(); };
        RenderScene();
    }

    void SetPeriod()
    {
        timer.Interval = TimeSpan.FromSeconds(Period.Value);
        Seconds.Text = $"  {Period.Value} 秒";
    }
    void ResetScene()
    {
        round=0;
        totals.Clear();
        previous=null;
        if (challenge!=null && Mode.SelectedIndex==0) Counter.Text=$"交互  {hits}";
        RenderScene();
    }
    void Generate(object sender, RoutedEventArgs e) { seed = Random.Shared.Next(); ResetScene(); }
    internal void Replay(object sender, RoutedEventArgs e)
    {
        if (!int.TryParse(Seed.Text, out int value) || value < 0) { Status.Text = "请输入有效的非负整数种子"; return; }
        Auto.IsChecked = false;
        seed = value;
        ResetScene();
    }
    internal void Advance(object? sender, EventArgs e)
    {
        if (challenge!=null) {
            if (challenge.Result==null) Grade(null);
            previous=challenge.Result;
        }
        round++; RenderScene(Change.SelectedIndex == 1);
    }
    void DisposeHosts()
    {
        foreach (var host in Board.Children.OfType<Border>().Select(b => ((DockPanel)b.Child).Children[1]).OfType<WindowsFormsHost>())
            host.Dispose();
        Board.Children.Clear();
    }
    void RenderScene(bool reuse = false)
    {
        bool stress=Mode.SelectedIndex==1;
        ColorOptions.Visibility=Abstain.Visibility=ColorBoard.Visibility=stress?Visibility.Visible:Visibility.Collapsed;
        StandardOptions.Visibility=Viewport.Visibility=Change.Visibility=OpacityLevel.Visibility=stress?Visibility.Collapsed:Visibility.Visible;
        Admin.IsEnabled=!stress && !elevated;
        if(stress) {RenderColor();return;}
        challenge=null;
        ColorBoard.Children.Clear();
        if (!reuse) DisposeHosts();
        Seed.Text = seed.ToString();
        items = Scene.Make(seed,(int)Level.Value,Engine.SelectedIndex,LanguageMode.SelectedIndex,Change.SelectedIndex,round);
        Count.Text = $"{Level.Value}  /  {items.Length} 个";
        Heading.Text = $"第 {round+1} 轮     {Engine.Text}     {LanguageMode.Text}";
        if (reuse)
        {
            updating = true;
            try {
                for(int j=0; j<items.Length; j++)
                {
                    var i = items[j];
                    var row = (DockPanel)((Border)Board.Children[j]).Child;
                    ((TextBlock)row.Children[0]).Text = $"{i.Id:00}   {Scene.Engines[i.Engine]}   {i.Text}";
                    var target = row.Children[1];
                    switch(target)
                    {
                        case Painted p: p.UpdateItem(i); break;
                        case WindowsFormsHost host:
                            host.Child!.AccessibleName = i.Text;
                            if (host.Child is System.Windows.Forms.ComboBox list) list.Items[0] = i.Text;
                            else host.Child.Text = i.Text;
                            break;
                        case TextBox input: input.Text = i.Text; break;
                        case ComboBox listBox:
                            int index = listBox.SelectedIndex;
                            listBox.ItemsSource = new[]{i.Text,"选项 B","选项 C"};
                            listBox.SelectedIndex = index;
                            break;
                        case ContentControl button: button.Content = i.Text; break;
                    }
                    if(target is Control) System.Windows.Automation.AutomationProperties.SetName(target,i.Text);
                }
            } finally { updating = false; }
            return;
        }
        foreach (var item in items)
        {
            var panel = new DockPanel();
            var label = new TextBlock { Text=$"{item.Id:00}   {Scene.Engines[item.Engine]}   {item.Text}", FontSize=11,
                TextTrimming=TextTrimming.CharacterEllipsis, Foreground=Brushes.DarkSlateGray, Margin=new Thickness(0,0,0,5) };
            DockPanel.SetDock(label, Dock.Top);
            panel.Children.Add(label);
            panel.Children.Add(Target(item));
            Board.Children.Add(new Border { Child=panel, Padding=new Thickness(9), Margin=new Thickness(4),
                Background=backing, Height=86, CornerRadius=new CornerRadius(4) });
        }
        Status.Text = $"场景已就绪   {seed}   /   {Change.Text}";
    }

    void Record(Item item, string action)
    {
        if (updating) return;
        Counter.Text = $"交互  {++hits}";
        Status.Text = $"{DateTime.Now:HH:mm:ss.fff}    #{item.Id:00}   {item.Text}   {action}";
        if (events.Count >= 2000) events.Dequeue();
        events.Enqueue(new { time=DateTimeOffset.Now, seed, round, item, action });
    }
    void Elevate(object sender, RoutedEventArgs e)
    {
        var start = new ProcessStartInfo(Environment.ProcessPath!) { UseShellExecute=true, Verb="runas" };
        start.Arguments = $"--admin {WindowsIdentity.GetCurrent().User!.Value} {seed} {Level.Value} {Engine.SelectedIndex} {LanguageMode.SelectedIndex} {Change.SelectedIndex} {round}";
        try { Process.Start(start)?.Dispose(); }
        catch (System.ComponentModel.Win32Exception ex) { Status.Text = ex.Message; }
    }
    void Import(object sender, RoutedEventArgs e)
    {
        var picker = new OpenFileDialog { Filter="视频|*.mp4;*.wmv;*.avi;*.mov;*.m4v" };
        if (picker.ShowDialog(this) != true) return;
        Play(picker.FileName);
    }
    internal void Play(string file)
    {
        ClearVideo(null,null);
        Video.Source = new Uri(file);
        Video.Play();
        Pause.IsEnabled = true;
    }
    void ToggleVideo(object sender, RoutedEventArgs e)
    {
        paused = !paused;
        if (paused) Video.Pause(); else Video.Play();
        Pause.Content = paused ? "继续" : "暂停";
    }
    void ClearVideo(object? sender, RoutedEventArgs? e)
    {
        Video.Close();
        Video.Source = null;
        paused = Pause.IsEnabled = false;
        Pause.Content = "暂停";
    }
    void Export(object sender, RoutedEventArgs e)
    {
        var picker = new SaveFileDialog { Filter="JSON|*.json", FileName=$"scene-{seed}-{round}.json" };
        if (picker.ShowDialog(this) != true) return;
        try
        {
            File.WriteAllText(picker.FileName, JsonSerializer.Serialize(new {seed, round, elevated,
                engine=Engine.SelectedIndex, language=LanguageMode.SelectedIndex, change=Change.SelectedIndex,
                level=Level.Value, items, events, challenge, previous, totals,
                colorSetup=challenge==null ? null : new {counts=densities[Density.SelectedIndex],
                    pattern=ColorStress.Modes[Pattern.SelectedIndex],jitter=Jitter.IsChecked==true}},
                new JsonSerializerOptions { WriteIndented=true }));
            Status.Text = "已导出场景与最近 2000 条事件";
        }
        catch(Exception ex) { Status.Text = ex.Message; }
    }
}
