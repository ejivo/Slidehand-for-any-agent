using System;
using System.Linq;

namespace WindowBench;

record Item(int Id, int Engine, int Kind, string Text);

static class Scene
{
    public static readonly string[] Engines = ["WPF", "WinForms / Win32", "自绘画布", "混合"];
    public static readonly string[] Languages = ["中英混合", "中文", "English", "逐轮中英交替", "生僻汉字", "日本語", "한국어"];
    public static readonly string[] Changes = ["全部随机", "只换文字", "只换控件", "只换位置"];
    const string Han = "春风明月江河星海花开云水山川林白雪光远帆青石桥雨松竹晨南北东西红茶日新故事影画梦天空";
    const string Rare = "龘齉爨麤饕餮曦翊霁玺鳞曌彧珏淼鑫垚燚犇焱靐鱻囍邕魑魅魍魉";
    static readonly string[] English = "Open Close Edit Find Sort Save Back Start Reset Pause Copy Next Move Read View".Split();
    static string Word(Random r, int lang, int i, int round)
    {
        string Pick(string chars) => new(Enumerable.Range(0, 3).Select(_ => chars[r.Next(chars.Length)]).ToArray());
        string en = English[r.Next(English.Length)];
        return lang switch {
            1 => Pick(Han), 2 => en, 3 => round % 2 == 0 ? Pick(Han) : en,
            4 => Pick(Rare), 5 => Pick("あいうえおかきくけこサクラミタ東京山川"),
            6 => Pick("한글바다하늘서울봄새빛나무"),
            _ => i % 3 == 0 ? Pick(Han) + " " + en : i % 3 == 1 ? en : Pick(Han)
        };
    }
    public static Item[] Make(int seed, int level, int engine, int lang, int change, int round)
    {
        Random Stream(int channel) => new(unchecked(seed * 7919 + channel * 31337 +
            (change == 0 || change == channel ? round * 1009 : 0)));
        var words = Stream(1);
        var types = Stream(2);
        var order = Stream(3);
        var items = Enumerable.Range(1, level * 6).Select(i => new Item(i,
            engine == 3 ? types.Next(3) : engine, types.Next(6),
            Word(words, lang, i, change is 0 or 1 ? round : 0))).ToArray();
        order.Shuffle(items);
        return items;
    }
}
