using System.Text.RegularExpressions;

record Step(string Text, string Expect, string? ExpectTitle=null, string? After=null);
record Mission(string Goal, string Summary, Step[] Allowed, string DoneWhen,
               int MaxSteps=8, int TimeoutMs=60000, bool RequireImage=false, string[]? ExactSteps=null,
               bool PixelOnly=false, bool VerifyWithModel=false, bool FocusButtons=false)
{
    static readonly Regex NamedButton=new(
        """\A(?:请?(?:点击|单击|选择|点选)“(?<label>[^“”\r\n]{1,160})”按钮[。.!！]?|(?:please )?click the button labeled "(?<label>[^"\r\n]{1,160})"[.!]?)\z""",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant | RegexOptions.NonBacktracking);
    // Visual words can request more evidence, never authorize an action.
    static readonly string[] VisualCues = ["看图","截图中","画面中","颜色","色块","红色","绿色","蓝色","黄色","高亮","图标",
        "in the screenshot","highlighted","blue button","red button","green button","icon shape"];
    public ExecutionPlan Compile()
    {
        static bool Label(string? s) => !string.IsNullOrWhiteSpace(s) && s.Length<=160 && !s.Any(char.IsControl);
        if (string.IsNullOrWhiteSpace(Goal) || Goal.Length>512 || Summary==null || Summary.Length>1024
            || !Label(DoneWhen) || Allowed is not {Length:>=1 and <=16}
            || MaxSteps is <1 or >24 || TimeoutMs is <1000 or >300000
            || Allowed.Any(a=>a==null || !Label(a.Text) || !Label(a.Expect) || a.Text==a.Expect
                || a.ExpectTitle is not null && !Label(a.ExpectTitle))
            || Allowed.Select(a=>a.Text).Distinct().Count()!=Allowed.Length
            || Allowed.Any(a=>a.After!=null && (a.After==a.Text || !Allowed.Any(previous=>previous.Text==a.After)))
            || !Allowed.Any(a=>a.Expect==DoneWhen))
            throw new InvalidDataException("invalid_task");
        // Direct matching is limited to unconditional, single-step tasks.
        bool direct=MaxSteps==1 && ExactSteps==null && Summary.Length==0 &&
            Allowed.All(s=>s.After==null && s.Expect==DoneWhen && s.ExpectTitle==null);
        bool color=ColorCheck.IsCommand(Goal);
        bool pixels=direct && !VerifyWithModel && !FocusButtons && color;
        if (PixelOnly && (!RequireImage || !pixels))
            throw new InvalidDataException("invalid_pixel_task");
        if (VerifyWithModel && ExactSteps!=null) throw new InvalidDataException("invalid_exact_steps");
        if (FocusButtons && (!direct || !RequireImage || !color))
            throw new InvalidDataException("invalid_focus_task");
        if(ExactSteps!=null) {
            if (ExactSteps.Length==0 || ExactSteps.Length>MaxSteps || ExactSteps.Distinct().Count()!=ExactSteps.Length)
                throw new InvalidDataException("invalid_exact_steps");
            for (int i=0;i<ExactSteps.Length;i++) {
                var step=Allowed.SingleOrDefault(a=>a.Text==ExactSteps[i]);
                if (step==null || (step.Expect==DoneWhen)!=(i==ExactSteps.Length-1)
                    || step.After!=null && !ExactSteps.Take(i).Contains(step.After))
                    throw new InvalidDataException("invalid_exact_steps");
            }
        }
        bool needsImage=RequireImage || color || ExactSteps==null &&
            VisualCues.Any(word=>Goal.Contains(word,StringComparison.OrdinalIgnoreCase));
        bool automatic=direct && !RequireImage && !VerifyWithModel;
        var named=automatic ? NamedButton.Match(Goal.Trim()) : Match.Empty;
        string? label=named.Success ? named.Groups["label"].Value : null;
        bool filter=automatic && !needsImage && label==null;
        return new(this,needsImage,pixels,label,filter ? Intent.Match(Goal) : null,filter);
    }
}

sealed record ExecutionPlan(Mission Task,bool NeedsImage,bool UsePixels,string? NamedTarget,
    string[]? Aliases,bool FilterText)
{
    public bool RulesOnly=>UsePixels || NamedTarget!=null || Aliases!=null ||
        Task.ExactSteps!=null && !NeedsImage;
}
