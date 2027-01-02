using System.Text.RegularExpressions;

static class Intent
{
    // Only whole, unconditional commands. An alias never expands the task's allowed actions.
    public static string[]? Match(string goal)
    {
        string phrase=goal.Trim().TrimEnd('。','!','！','.');
        if(phrase.StartsWith('请')) phrase=phrase[1..];
        var setting=DeviceSetting.Match(phrase);
        if(setting.Success) {
            string device=setting.Groups[1].Value, property=setting.Groups[2].Value;
            return [device+property,device+property+"设置",device+"的"+property+"设置"];
        }
        return phrase switch {
            "按时间从最近到最早排序" or "按时间从新到旧排序" or "最新优先" or "按时间降序" or "从新到旧" =>
                ["时间降序","最新优先","从新到旧","时间从新到旧","Newest first"],
            "按时间从最早到最近排序" or "按时间从旧到新排序" or "最早优先" or "按时间升序" or "从旧到新" =>
                ["时间升序","最早优先","从旧到新","时间从旧到新","Oldest first"],
            "价格从低到高" or "按价格从低到高排序" or "按价格升序" or "最低价优先" =>
                ["价格升序","价格从低到高","最低价优先","Price: low to high"],
            "价格从高到低" or "按价格从高到低排序" or "按价格降序" or "最高价优先" =>
                ["价格降序","价格从高到低","最高价优先","Price: high to low"],
            "上一页" or "返回上一页" or "回到上一页" or "翻到上一页" => ["上一页","前一页","Previous page"],
            "下一页" or "前往下一页" or "翻到下一页" => ["下一页","后一页","Next page"],
            "全选" or "选择全部" or "选中全部" => ["全选","选择全部","Select all"],
            _=>null
        };
    }

    static readonly Regex DeviceSetting=new(
        @"\A(?:打开|查看)(耳机|扬声器|麦克风|显示器|屏幕|键盘|鼠标|触控板|摄像头)的(音量|亮度|分辨率|灵敏度|速度|刷新率)设置\z",
        RegexOptions.NonBacktracking);
    static readonly Regex RecordId=new(
        @"\A请?(?:找到|查看|打开|选择)编号为\s*(?<id>[0-9]{1,20})\s*的记录(?:，务必核对完整编号)?[。！!]?\z",
        RegexOptions.NonBacktracking);
    static readonly Regex RecordLabel=new(
        @"\A(?:打开|查看|选择)?记录(?:编号)?\s*[:：#]?\s*(?<id>[0-9]{1,20})\z",
        RegexOptions.NonBacktracking);
    static readonly Regex Feature=new(@"[\p{IsCJKUnifiedIdeographs}]{2,}|[a-zA-Z]{3,}",RegexOptions.NonBacktracking);

    // Keep original lab indices. Weak matches or ties at the cutoff leave the full set intact.
    public static List<(Target Node,Step Rule)> Filter(string goal,List<(Target Node,Step Rule)> input,
        Target[] controls,out bool ambiguous)
    {
        ambiguous=false;
        var id=RecordId.Match(goal.Trim());
        if(id.Success) {
            string value=id.Groups["id"].Value;
            bool Matches(Target t)=>RecordLabel.Match(t.Text.Trim()).Groups["id"].Value==value;
            ambiguous=controls.Count(t=>Matches(t) && t.Role is "Button" or "button" or "Hyperlink" or "link")>1;
            return input.Where(x=>Matches(x.Node)).ToList();
        }
        if(input.Count<=4 || goal.Any(char.IsDigit) || goal.Contains('不') || goal.Contains('别') ||
           goal.Contains('除') || goal.Contains("取消",StringComparison.Ordinal)) return input;
        var words=new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach(Match word in Feature.Matches(goal)) {
            if(char.IsAscii(word.Value[0])) words.Add(word.Value);
            else for(int i=1;i<word.Length;i++) words.Add(word.Value.Substring(i-1,2));
        }
        words.ExceptWith(["点击","查看","设置","找到","打开","选择","click","open","view","select","the","and"]);
        if(words.Count==0) return input;
        int Rank(Target node)=>words.Count(w=>node.Text.Contains(w,StringComparison.OrdinalIgnoreCase));
        var ranked=input.Select(x=>(item:x,score:Rank(x.Node))).OrderByDescending(x=>x.score).ToArray();
        if(ranked[0].score<2 || ranked[4].score!=0) return input;
        int keep=Math.Max(2,ranked.Count(x=>x.score>0));
        if(ranked[keep-1].score==ranked[keep].score) return input;
        return ranked.Take(keep).Select(x=>x.item).ToList();
    }
}
