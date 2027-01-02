using System.Drawing;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text.RegularExpressions;

// One bounded, ephemeral set of button descriptors. Never cache the selected action.
sealed class ColorHistory
{
    readonly Dictionary<ImageRegion,(byte[] Digest,string Color)> previous=[];
    string? scope;
    public int Reused {get;private set;}
    public int Analyzed {get;private set;}
    public void Begin(string? window,ImageRegion[] regions) {
        if(string.IsNullOrWhiteSpace(window) || window!=scope) previous.Clear();
        else foreach(var old in previous.Keys.Where(b=>!regions.Contains(b)).ToArray()) previous.Remove(old);
        scope=window;
        Reused=Analyzed=0;
    }
    public string? Classify(ImageRegion box,ReadOnlySpan<int> samples) {
        byte[] digest=SHA256.HashData(MemoryMarshal.AsBytes(samples));
        if(previous.TryGetValue(box,out var item) && digest.AsSpan().SequenceEqual(item.Digest)) {
            Reused++;
            return item.Color;
        }
        Analyzed++;
        string? color=ColorCheck.DominantColor(samples);
        if(color==null) previous.Remove(box);
        else previous[box]=(digest,color);
        return color;
    }
}

internal static class ColorCheck
{
    // Match the entire instruction. A color inside a label or a second condition is not a color command.
    static readonly Regex Command = new(
        @"\A(?:请?(?:点击|单击|选择|点选)(?:背景色?|底色|填充色)(?:为|是)(?<color>红|橙|黄|绿|青|蓝|紫|白|黑|灰|粉红)色的按钮[。.!！]?|(?:please )?(?:click|select) the button with (?:a |an )?(?<color>red|orange|yellow|green|cyan|blue|purple|white|black|gray|grey|pink) background[.!]?)\z",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.NonBacktracking);

    public static bool IsCommand(string goal) => Command.IsMatch(goal.Trim());

    public static int? Match(string goal, Frame frame, int[] allowedIndices,ColorHistory? cache=null,string? scope=null)
    {
        var command=Command.Match(goal.Trim());
        if (!command.Success) return null;
        if (frame.Regions is not {Length:>0} regions || allowedIndices.Length==0 ||
            allowedIndices.Length!=allowedIndices.Distinct().Count()) return -1;
        string target=command.Groups["color"].Value.ToLowerInvariant() switch {
            "红"=>"red","橙"=>"orange","黄"=>"yellow","绿"=>"green","青"=>"cyan","蓝"=>"blue",
            "紫"=>"purple","白"=>"white","黑"=>"black","灰" or "grey"=>"gray","粉红"=>"pink",
            var english=>english
        };
        try {
            using var data=new MemoryStream(Convert.FromBase64String(frame.Data),writable:false);
            using var bitmap=new Bitmap(data);
            cache?.Begin(scope,regions);
            Span<int> samples=stackalloc int[128];
            int found=-1;
            foreach (int index in allowedIndices) {
                var matches=regions.Where(r=>r.Index==index).ToArray();
                if (index<0 || matches.Length!=1) return -1;
                var box=matches[0];
                if (box.Width<12 || box.Height<12 || box.X<0 || box.Y<0 ||
                    box.X>bitmap.Width-box.Width || box.Y>bitmap.Height-box.Height) return -1;
                if (regions.Any(other=>other.Index!=index &&
                    other.X<box.X+box.Width && other.X+other.Width>box.X &&
                    other.Y<box.Y+box.Height && other.Y+other.Height>box.Y)) return -1;
                Sample(bitmap,box,samples);
                string? color=cache==null?DominantColor(samples):cache.Classify(box,samples);
                if (color==null) return -1;
                if (color!=target) continue;
                if (found!=-1) return -1;
                found=index;
            }
            return found;
        } catch (Exception e) when (e is ArgumentException or FormatException or OutOfMemoryException
                                    or System.Runtime.InteropServices.ExternalException) {
            return -1;
        }
    }

    static void Sample(Bitmap image, ImageRegion box,Span<int> samples)
    {
        // Sample each quadrant separately. Skip the outer 10% and the central text band.
        for (int q=0;q<4;q++) {
            for (int i=0;i<8;i++) {
                for (int j=0;j<4;j++) {
                    int x=box.X+box.Width*(11+5*i+43*(q%2))/100;
                    int y=box.Y+box.Height*(12+6*j+57*(q/2))/100;
                    samples[32*q+4*i+j]=image.GetPixel(x,y).ToArgb();
                }
            }
        }
    }
    internal static string? DominantColor(ReadOnlySpan<int> samples) {
        string? common=null;
        for (int q=0;q<4;q++) {
            var votes=new Dictionary<string,int>();
            foreach (int value in samples.Slice(32*q,32)) {
                var pixel=Color.FromArgb(value);
                if (pixel.A<250) return null;
                var shade=Classify(pixel);
                if (shade!=null) votes[shade]=votes.GetValueOrDefault(shade)+1;
            }
            var winner=votes.FirstOrDefault(v=>v.Value>=23).Key;
            if (winner==null || common!=null && winner!=common) return null;
            common=winner;
        }
        return common;
    }

    static string? Classify(Color c)
    {
        int max=Math.Max(c.R,Math.Max(c.G,c.B)),min=Math.Min(c.R,Math.Min(c.G,c.B));
        if (max-min<=16) return max switch { <=32=>"black",>=232=>"white",>=56 and <=208=>"gray",_=>null };
        if (max<80 || max-min<50 || min>max*0.64) return null;
        // Leave gaps at hue boundaries instead of forcing an uncertain sample into a neighboring category.
        return c.GetHue() switch {
            <13 or >=346=>"red", >=20 and <=40=>"orange", >=48 and <=69=>"yellow",
            >=88 and <=152=>"green", >=168 and <=190=>"cyan", >=207 and <=254=>"blue",
            >=265 and <=303=>"purple", >=320 and <=338=>"pink", _=>null
        };
    }
}
