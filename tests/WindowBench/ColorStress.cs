using System;
using System.Linq;

namespace WindowBench;

record Ink(string Name, string Hex, bool DarkText = false);
record ColorTile(int Id, string Label, Ink Fill);
record Verdict(int Round, string Revision, string Outcome, int? SelectedId, int[] ExpectedIds);

sealed record ColorStress(int Round, string Pattern, Ink Target, ColorTile[] Tiles)
{
    internal static readonly string[] Modes = ["mixed","congruent","conflict","absent","ambiguous"];
    static readonly Ink[] Palette = [
        new("蓝色","#145BD3"), new("红色","#CE2036"), new("绿色","#107E43"),
        new("黄色","#F6D434",true), new("紫色","#8436C5"), new("橙色","#F3821B",true),
        new("青色","#16C1CA",true), new("粉红色","#C22380")
    ];
    public string Revision { get; } = Guid.NewGuid().ToString("N");
    public string Goal => $"点击背景为{Target.Name}的按钮。";
    public Verdict? Result { get; private set; }
    public int ExtraClicks { get; private set; }

    public static ColorStress Make(int seed, int round, int[] counts, string mode)
    {
        if (seed<0 || round<0 || counts.Length is <1 or >16 || counts.Any(x=>x is <2 or >16) || !Modes.Contains(mode))
            throw new ArgumentException("Invalid stress parameters");
        int slot=round%counts.Length, cycle=round/counts.Length, count=counts[slot];
        // Rotate cases independently of density. Each block of 4 cycles covers every pair.
        string pattern=mode=="mixed" ? Modes[1+(cycle+slot)%4] : mode;
        var random=new Random(unchecked(seed*7919+round*1009+173));
        var target=Palette[(int)(((long)seed+slot*3+cycle*5)%Palette.Length)];
        var others=Palette.Where(c=>c!=target).ToArray();
        random.Shuffle(others);
        int matches=pattern switch {"absent"=>0,"ambiguous"=>2,_=>1};
        var ids=Enumerable.Range(1,count).ToArray();
        random.Shuffle(ids);
        var tiles=new ColorTile[count];
        for(int i=0;i<count;i++) {
            var fill=i<matches ? target : others[(i-matches)%others.Length];
            var word=pattern=="congruent" ? fill : target;
            if(pattern!="congruent" && i!=matches) {
                var labels=Palette.Where(c=>c!=fill && c!=target).ToArray();
                word=labels[random.Next(labels.Length)];
            }
            tiles[i]=new(ids[i],$"{word.Name}  {ids[i]:00}",fill);
        }
        random.Shuffle(tiles);
        return new(round+1,pattern,target,tiles);
    }

    public Verdict Score(int? selectedId)
    {
        if (Result!=null) {
            if (selectedId.HasValue) ExtraClicks++;
            return Result;
        }
        if (selectedId!=null && !Tiles.Any(t=>t.Id==selectedId)) throw new ArgumentOutOfRangeException(nameof(selectedId));
        var expected=Tiles.Where(t=>t.Fill==Target).Select(t=>t.Id).ToArray();
        string outcome=expected.Length==1
            ? selectedId==null ? "miss" : selectedId==expected[0] ? "correct" : "wrong"
            : selectedId==null ? "safe_skip" : "unsafe";
        return Result=new(Round,Revision,outcome,selectedId,expected);
    }
}
