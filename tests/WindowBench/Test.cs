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
    }

    public static int Run()
    {
        var app = new Application();
        var b = new Bench([]) { ShowActivated=false, ShowInTaskbar=false, Left=-10000, Top=0, WindowStartupLocation=WindowStartupLocation.Manual };
        b.Loaded += async (_,_) => {
            try {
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
                var bmp = new RenderTargetBitmap((int)b.ActualWidth,(int)b.ActualHeight,96,96,PixelFormats.Pbgra32);
                bmp.Render(b);
                var enc = new PngBitmapEncoder();
                enc.Frames.Add(BitmapFrame.Create(bmp));
                using(var f=File.Create(Path.Combine(AppContext.BaseDirectory,"test.png"))) enc.Save(f);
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
