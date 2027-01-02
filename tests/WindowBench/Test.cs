using System;
using System.Linq;
using System.IO;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Threading.Tasks;
using System.Net.Http;
using System.Text.Json;
using System.Windows.Controls;
using System.Windows.Forms.Integration;
using F = System.Windows.Forms;

namespace WindowBench;

static class Test
{
    static async Task VerifyEndpoint(Bench b, HttpClient client)
    {
        async Task<JsonElement> Read()
        {
            using var doc = JsonDocument.Parse(await client.GetStringAsync(b.Address));
            return doc.RootElement.Clone();
        }
        b.Change.SelectedIndex = 1;
        b.LanguageMode.SelectedIndex = 3;
        b.Level.Value = 10;
        for (int mode=0; mode<4; mode++)
        {
            b.Engine.SelectedIndex=mode;
            var initial = await Read();
            b.Advance(null, EventArgs.Empty);
            var changed = await Read();
            if (changed.GetProperty("round").GetInt32()!=2 ||
                changed.GetProperty("controls")[0].GetProperty("label").GetString()==initial.GetProperty("controls")[0].GetProperty("label").GetString())
                throw new Exception($"Stale round or label in mode {mode}");
            if (initial.GetProperty("hits").GetInt32() != changed.GetProperty("hits").GetInt32())
                throw new Exception($"Programmatic changes generated hits in mode {mode}");
            foreach(var row in changed.GetProperty("controls").EnumerateArray())
            {
                string? text = row.GetProperty("text").GetString();
                bool slider = row.GetProperty("kind").GetString() is "Slider" or "TrackBar";
                if(slider ? text != null : text != row.GetProperty("label").GetString())
                    throw new Exception($"Unexpected control text {row}");
            }
            if(mode is 0 or 1)
            {
                var targets = b.Board.Children.OfType<Border>()
                    .Select(row => ((DockPanel)row.Child).Children[1]).ToArray();
                if(mode == 0)
                {
                    targets.OfType<TextBox>().First().Text="测试 Input";
                    targets.OfType<ComboBox>().First().SelectedIndex=1;
                }
                else
                {
                    var native = targets.OfType<WindowsFormsHost>().Select(host=>host.Child);
                    native.OfType<F.TextBox>().First().Text="测试 Input";
                    native.OfType<F.ComboBox>().First().SelectedIndex=1;
                }
                var edited = await Read();
                var current = edited.GetProperty("controls").EnumerateArray().Select(c => c.GetProperty("text").GetString()).ToArray();
                if(!current.Contains("测试 Input") || !current.Contains("选项 B"))
                    throw new Exception("Current selection missing");
            }
        }
        b.Engine.SelectedIndex = 2;
        b.Viewport.ScrollToVerticalOffset(60);
        var scrolled = await Read();
        var rows = scrolled.GetProperty("controls");
        if (!rows[0].GetProperty("visible").GetBoolean() || rows[0].GetProperty("fullyVisible").GetBoolean() ||
            !rows[10].GetProperty("fullyVisible").GetBoolean() || rows[59].GetProperty("visible").GetBoolean())
            throw new Exception("Incorrect visible bounds after scrolling");
        b.Viewport.ScrollToHome();
        b.Mode.SelectedIndex=1;
        b.Change.SelectedIndex=0;
        b.Seed.Text="72";
        b.Replay(b,new RoutedEventArgs());
        for(int round=0;round<16;round++) {
            var live=await Read();
            var info=live.GetProperty("challenge");
            var expected=ColorStress.Make(72,round,[4,8,12,16],"mixed");
            var tiles=live.GetProperty("controls");
            if (info.GetProperty("result").ValueKind!=JsonValueKind.Null ||
                info.TryGetProperty("expectedIds",out _) || tiles.GetArrayLength()!=expected.Tiles.Length ||
                tiles.EnumerateArray().Any(row=>row.TryGetProperty("fill",out _) || !row.GetProperty("fullyVisible").GetBoolean()))
                throw new Exception("Stress layout or answer disclosure");
            if(round==2) Render(b,"test-color.png");
            var oldRevision=info.GetProperty("revision").GetString();
            int? selected=null;
            if(expected.Pattern is "congruent" or "conflict") {
                var pos=Array.FindIndex(expected.Tiles,t=>t.Fill==expected.Target);
                selected=expected.Tiles[pos].Id;
                var button=(Button)b.ColorBoard.Children[pos];
                button.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                b.UpdateLayout();
                if (button.Template.FindName("Selection",button) is not Border { Visibility: Visibility.Visible })
                    throw new Exception("Selection outline missing");
                if (round==1) Render(b,"test-color-selected.png");
                button.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
                if ((await Read()).GetProperty("challenge").GetProperty("extraClicks").GetInt32()!=1)
                    throw new Exception("Double click not tracked");
            }
            b.Advance(null,EventArgs.Empty);
            var next=(await Read()).GetProperty("challenge");
            var previous=next.GetProperty("previous");
            if(next.GetProperty("revision").GetString()==oldRevision ||
               previous.GetProperty("revision").GetString()!=oldRevision ||
               previous.GetProperty("outcome").GetString()!=(selected.HasValue?"correct":"safe_skip"))
                throw new Exception("Incorrect stress score");
        }
        var uniform=await Read();
        b.Jitter.IsChecked=true;
        var varied=await Read();
        b.Replay(b,new RoutedEventArgs());
        var replay=await Read();
        if (!varied.GetProperty("challenge").GetProperty("jitter").GetBoolean() ||
            varied.GetProperty("controls").GetRawText()!=replay.GetProperty("controls").GetRawText() ||
            varied.GetProperty("controls")[0].GetProperty("rect").GetRawText()==uniform.GetProperty("controls")[0].GetProperty("rect").GetRawText())
            throw new Exception("Layout variation not reproducible");
        for (int i=0;i<3;i++) b.Advance(null,EventArgs.Empty);
        Render(b,"test-jitter.png");
        b.Mode.SelectedIndex=0;
        if((await Read()).TryGetProperty("challenge",out _)) throw new Exception("Stress mode did not close");
    }

    static void Render(Bench b,string name)
    {
        b.UpdateLayout();
        var bmp=new RenderTargetBitmap((int)b.ActualWidth,(int)b.ActualHeight,96,96,PixelFormats.Pbgra32);
        bmp.Render(b);
        var encoder=new PngBitmapEncoder();
        encoder.Frames.Add(BitmapFrame.Create(bmp));
        using var f=File.Create(Path.Combine(AppContext.BaseDirectory,name));
        encoder.Save(f);
    }

    static void VerifyColorCases()
    {
        int[] counts=[4,8,12,16];
        for(int seed=0;seed<32;seed++)
        for(int round=0;round<16;round++) {
            var scene=ColorStress.Make(seed,round,counts,"mixed");
            var replay=ColorStress.Make(seed,round,counts,"mixed");
            var unique=scene.Pattern is "congruent" or "conflict";
            int expected=unique?1:scene.Pattern=="absent"?0:2;
            if(!replay.Tiles.SequenceEqual(scene.Tiles) || replay.Revision==scene.Revision ||
               scene.Tiles.Count(t=>t.Fill==scene.Target)!=expected ||
               scene.Tiles.DistinctBy(t=>t.Id).Count()!=scene.Tiles.Length ||
               scene.Tiles.Any(t=>t.Label.StartsWith(t.Fill.Name+" ")!=(scene.Pattern=="congruent")))
                throw new Exception("Stress generator");
            int wrong=scene.Tiles.First(t=>t.Fill!=scene.Target).Id;
            if(scene.Score(wrong).Outcome!=(unique?"wrong":"unsafe") ||
               scene.Score(null).SelectedId!=wrong || replay.Score(null).Outcome!=(unique?"miss":"safe_skip"))
                throw new Exception("Incorrect failure score");
        }
    }

    public static int Run()
    {
        var app = new Application();
        var b = new Bench([]) { ShowActivated=false, ShowInTaskbar=false, Left=-10000, Top=0, WindowStartupLocation=WindowStartupLocation.Manual };
        b.Loaded += async (_,_) => {
            try {
                VerifyColorCases();
                b.Seed.Text = "72";
                b.Replay(b, new RoutedEventArgs());
                for(int mode=0; mode<4; mode++)
                {
                    b.Engine.SelectedIndex=mode;
                    b.Level.Value=10;
                    b.Change.SelectedIndex=1;
                    b.LanguageMode.SelectedIndex=3;
                    var first = b.Board.Children[0];
                    b.Advance(null, EventArgs.Empty);
                    if (first != b.Board.Children[0]) throw new Exception("Control replacement");
                    b.UpdateLayout();
                    if (b.Board.Children.Count != 60) throw new Exception("Count");
                    for(int lang=0; lang<7; lang++)
                    for(int change=0; change<4; change++)
                    {
                        var a = Scene.Make(72,10,mode,lang,change,0);
                        var next = Scene.Make(72,10,mode,lang,change,1);
                        if (!a.SequenceEqual(Scene.Make(72,10,mode,lang,change,0)) ||
                            change==3 && !a.OrderBy(i=>i.Id).SequenceEqual(next.OrderBy(i=>i.Id)) ||
                            change==1 && !a.Select(i=>i with {Text=""}).SequenceEqual(next.Select(i=>i with {Text=""})))
                            throw new Exception("Replay");
                    }
                }
                using var client = new HttpClient { Timeout=TimeSpan.FromSeconds(4) };
                for(int n=0; n<40 && b.Address==null; n++) await Task.Delay(50);
                if (b.Address==null) throw new Exception("Endpoint unavailable");
                await VerifyEndpoint(b, client);
                b.Engine.SelectedIndex=0;
                b.Change.SelectedIndex=0;
                b.Level.Value=4;
                using var post = await client.PostAsync(b.Address, null);
                if((int)post.StatusCode!=405) throw new Exception("POST accepted");
                client.DefaultRequestHeaders.Add("Origin","https://example.org");
                using var cross = await client.GetAsync(b.Address);
                if((int)cross.StatusCode!=403) throw new Exception("Origin accepted");
                b.UpdateLayout();
                Render(b,"test.png");
                var video=Path.Combine(AppContext.BaseDirectory,"test.mp4");
                if(File.Exists(video)){
                    b.Play(video);
                    await Task.Delay(2200);
                    if(b.Video.NaturalVideoWidth==0 || b.Video.Position.TotalMilliseconds<=0)
                        throw new Exception("Video "+b.Status.Text);
                }
                app.Shutdown(0);
            } catch(Exception e) {
                File.WriteAllText(Path.Combine(AppContext.BaseDirectory,"failure.txt"),e.ToString());
                app.Shutdown(1);
            }
        };
        return app.Run(b);
    }
}
