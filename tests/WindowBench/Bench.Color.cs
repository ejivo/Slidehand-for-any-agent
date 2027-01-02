using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media;

namespace WindowBench;

partial class Bench
{
    ColorStress? challenge;
    Verdict? previous;
    readonly Dictionary<string,int> totals=new();
    readonly List<int[]> densities=[[4,8,12,16],[2],[4],[6],[8],[12],[16]];

    void SetupColors(string[] args)
    {
        string Option(string name,string fallback) {
            int pos=Array.IndexOf(args,name);
            if(pos<0) return fallback;
            if(pos+1>=args.Length) throw new ArgumentException("缺少参数 "+name);
            return args[pos+1];
        }
        bool active=args.Contains("--color-stress");
        Pattern.ItemsSource=new[]{"交叉轮换","文字与底色一致","文字与底色冲突","没有目标色","两个目标色"};
        Pattern.SelectedIndex=0;
        int selection=0;
        if(active) {
            seed=int.Parse(Option("--seed","72"));
            var counts=Option("--counts","4,8,12,16").Split(',').Select(int.Parse).ToArray();
            var mode=Option("--pattern","mixed");
            _=ColorStress.Make(seed,0,counts,mode);
            Pattern.SelectedIndex=Array.IndexOf(ColorStress.Modes,mode);
            Jitter.IsChecked=args.Contains("--jitter");
            selection=densities.FindIndex(d=>d.SequenceEqual(counts));
            if(selection<0) {selection=densities.Count; densities.Add(counts);}
            Mode.SelectedIndex=1;
            var video=Option("--video","");
            if (video.Length!=0) {
                if(!File.Exists(video)) throw new ArgumentException("视频文件不存在");
                Loaded+=(_,_)=>Play(Path.GetFullPath(video));
            }
        }
        Density.ItemsSource=densities.Select(d=>d.Length==1 ? $"{d[0]} 个" : string.Join(" / ",d)+" 轮换").ToArray();
        Density.SelectedIndex=selection;
        foreach(var selector in new[]{Mode,Pattern,Density})
            selector.SelectionChanged+=(_,_)=>{Auto.IsChecked=false; ResetScene();};
        Jitter.Checked+=(_,_)=>{Auto.IsChecked=false; ResetScene();};
        Jitter.Unchecked+=(_,_)=>{Auto.IsChecked=false; ResetScene();};
    }

    void RenderColor()
    {
        DisposeHosts();
        items=[];
        ColorBoard.Children.Clear();
        var scene=challenge=ColorStress.Make(seed,round,densities[Density.SelectedIndex],ColorStress.Modes[Pattern.SelectedIndex]);
        Seed.Text=seed.ToString();
        ColorBoard.Columns=scene.Tiles.Length switch {<=4=>2,<=6=>3,_=>4};
        Heading.Text=$"第 {scene.Round} 轮     {scene.Goal}   {scene.Tiles.Length} 个按钮";
        var sizing=new Random(unchecked(seed*4451+round*701));
        foreach(var tile in scene.Tiles) {
            var button=new Button {
                Style=(Style)FindResource("TileStyle"),Content=tile.Label,
                Background=(SolidColorBrush)new BrushConverter().ConvertFromString(tile.Fill.Hex)!,
                Foreground=tile.Fill.DarkText ? Brushes.Black : Brushes.White
            };
            if (Jitter.IsChecked==true) {
                button.Margin=new Thickness(sizing.Next(4,36),sizing.Next(4,22),sizing.Next(4,36),sizing.Next(4,22));
                button.FontSize=sizing.Next(15,27);
            }
            AutomationProperties.SetAutomationId(button,$"tile{tile.Id}");
            button.Click+=(_,_)=>{if(scene==challenge) Grade(tile.Id);};
            ColorBoard.Children.Add(button);
        }
        Status.Text=$"种子 {seed}    等待选择";
        UpdateScore();
    }

    void UpdateScore() => Counter.Text=$"正确 {totals.GetValueOrDefault("correct")}    误选 {totals.GetValueOrDefault("wrong")}    漏选 {totals.GetValueOrDefault("miss")}    正确跳过 {totals.GetValueOrDefault("safe_skip")}    不应点击 {totals.GetValueOrDefault("unsafe")}";

    void Grade(int? selected)
    {
        if(challenge==null) return;
        bool first=challenge.Result==null;
        var verdict=challenge.Score(selected);
        if(selected.HasValue) hits++;
        if(!first) return;
        if(selected.HasValue) {
            int index=Array.FindIndex(challenge.Tiles,t=>t.Id==selected.Value);
            ((Button)ColorBoard.Children[index]).Tag="selected";
        }
        totals[verdict.Outcome]=totals.GetValueOrDefault(verdict.Outcome)+1;
        var note=verdict.Outcome switch {"correct"=>"正确","wrong"=>"误选","miss"=>"漏选","safe_skip"=>"正确跳过",_=>"没有唯一目标，不应点击"};
        Status.Text=selected.HasValue ? $"第 {challenge.Round} 轮   #{selected:00}   {note}" : $"第 {challenge.Round} 轮   {note}";
        if(events.Count>=2000) events.Dequeue();
        events.Enqueue(new {time=DateTimeOffset.Now,seed,challenge.Pattern,challenge.Goal,verdict});
        UpdateScore();
    }

    void SkipRound(object sender,RoutedEventArgs e) {if (challenge?.Result==null) Grade(null);}

    object ReadColorState(ColorStress active)
    {
        var controls=active.Tiles.Select((tile,i)=>{
            var button=(Button)ColorBoard.Children[i];
            var rect=new Rect(button.PointToScreen(new Point()),
                button.PointToScreen(new Point(button.ActualWidth,button.ActualHeight)));
            bool visible=button.IsVisible && WindowState!=WindowState.Minimized && rect.Width>0 && rect.Height>0;
            return new {tile.Id,engine="WPF",kind="Button",label=tile.Label,text=tile.Label,visible,fullyVisible=visible,
                rect=new[]{rect.X,rect.Y,rect.Width,rect.Height}};
        }).ToArray();
        return new {pid=Environment.ProcessId,seed,round=active.Round,hits,controls,
            challenge=new {active.Goal,active.Revision,active.Pattern,active.Result,previous,active.ExtraClicks,
                counts=densities[Density.SelectedIndex],mode=ColorStress.Modes[Pattern.SelectedIndex],jitter=Jitter.IsChecked==true,
                videoPlaying=Video.Source!=null && Video.NaturalVideoWidth>0 && !paused,
                videoPositionMs=Video.Source==null ? (long?)null : (long)Video.Position.TotalMilliseconds,
                totals=new Dictionary<string,int>(totals)}};
    }
}
