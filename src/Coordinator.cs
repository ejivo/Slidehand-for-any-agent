using System.Diagnostics;
using System.Text.Json;

record Target(int Index, string Role, string Text);
record Report(string ObservationId, Target[] Controls, bool Partial=false, Frame? Image=null, bool CanImage=false,string? WindowScope=null)
{
    public static Report Read(JsonElement raw)
    {
        if(!raw.GetProperty("ok").GetBoolean()) throw Failure(raw);
        var nodes=raw.GetProperty("controls").EnumerateArray()
            .Select(r=>new Target(r[0].GetInt32(),r[1].GetString()!,r[2].GetString()!)).ToArray();
        string id=raw.GetProperty("observation_id").GetString()!;
        return new Report(id,nodes,raw.TryGetProperty("partial",out var p) && p.GetBoolean(),
            raw.TryGetProperty("image",out var image) ? Frame.Read(image,id) : null,
            raw.TryGetProperty("can_image",out var can) && can.GetBoolean(),
            raw.TryGetProperty("window_scope",out var scope) ? scope.GetString() : null);
    }
    public static Exception Failure(JsonElement raw) => new InvalidDataException(
        raw.TryGetProperty("error",out var e) && e.ValueKind==JsonValueKind.String ? e.GetString() : "executor_error");
}

record Dispatch(string ObservationId,int Index,string Text,string Expect,string? ExpectTitle)
{
    public string Op => "invoke";
    public string Input => "uia";
}
record Outcome(string Status,string Reason,int Completed,Dispatch? Request=null,
               long? DecisionMs=null,int? CompletionTokens=null,double? PromptMs=null,double? GenerationMs=null,
               bool? ImageUsed=null,string? Tier=null,string? ObservationId=null,
               int? ProposedIndex=null,bool? ColorVerified=null,long? PixelMs=null,
               int? CandidatesBefore=null,int? CandidatesAfter=null,int? ReusedRegions=null,int? AnalyzedRegions=null);

sealed class Coordinator
{
    readonly Mission mission;
    readonly Stopwatch clock=Stopwatch.StartNew();
    readonly HashSet<string> observed=[];
    readonly List<string> history=[];
    Dispatch? pending;
    Report? awaitingImage;
    bool stopped;
    internal Frame? Preview {get;private set;}

    readonly ColorHistory colors;
    readonly ExecutionPlan plan;
    public Coordinator(Mission task,ColorHistory? historyCache=null) : this(task.Compile(),historyCache) {}
    public Coordinator(ExecutionPlan plan,ColorHistory? historyCache) {
        this.plan=plan;
        mission=plan.Task;
        colors=historyCache??new();
    }
    public int Remaining => Math.Max(0,mission.TimeoutMs-(int)clock.ElapsedMilliseconds);
    public Report AttachImage(JsonElement input)
    {
        var original=awaitingImage ?? throw new InvalidDataException("unexpected_image");
        var image=Frame.Read(input,original.ObservationId);
        return original with {Image=image,CanImage=false};
    }
    Outcome RequestImage(Report scene,string reason,long? decisionMs=null)
    {
        awaitingImage=scene;
        return new("need_image",reason,history.Count,DecisionMs:decisionMs,ObservationId:scene.ObservationId);
    }
    public Outcome End(string reason,bool done=false)
    {
        stopped=true;
        return new(done?"done":"handoff",reason,history.Count);
    }

    public Outcome? Accept(JsonElement receipt)
    {
        if(stopped || pending==null) return End("unexpected_receipt");
        if(!receipt.GetProperty("ok").GetBoolean()) return End(Report.Failure(receipt).Message);
        if(!receipt.TryGetProperty("verified",out var v) || v.ValueKind!=JsonValueKind.True
           || !receipt.TryGetProperty("label",out var label) || label.GetString()!=pending.Expect
           || (pending.ExpectTitle!=null && (!receipt.TryGetProperty("navigated",out var n) || n.ValueKind!=JsonValueKind.True)))
            return End("outcome_unknown");
        history.Add(pending.Text);
        bool done=pending.Expect==mission.DoneWhen;
        pending=null;
        if(done) return End("verified",true);
        if(history.Count>=mission.MaxSteps) return End("step_limit");
        return null;
    }

    public async Task<Outcome> Next(Report scene, Func<string,int,CancellationToken,Task<int>> choose,CancellationToken ct)
    {
        Preview=null;
        if(stopped || pending!=null) return End("receipt_required");
        if(Remaining==0) return End("timeout");
        if (CheckObservation(scene) is { } rejected) return rejected;
        var allowed=new List<(Target Node,Step Rule)>();
        if (CollectAllowed(scene,allowed) is { } outcome) return outcome;
        if (plan.UsePixels) return SelectColor(scene,allowed);
        if (scene.Image==null && mission.ExactSteps!=null) {
            if(scene.Partial) return End("incomplete_observation");
            return Select(scene,allowed.Single()) with {Tier="exact",ImageUsed=false};
        }
        return await AskModel(scene,allowed,choose,ct);
    }

    Outcome Select(Report scene,(Target Node,Step Rule) candidate)
    {
        var (node,rule)=candidate;
        pending=new(scene.ObservationId,node.Index,node.Text,rule.Expect,rule.ExpectTitle);
        return new("dispatch","selected",history.Count,pending);
    }

    Outcome? CheckObservation(Report scene)
    {
        if (awaitingImage!=null) {
            if (scene.Image==null || scene.ObservationId!=awaitingImage.ObservationId ||
                !ReferenceEquals(scene.Controls,awaitingImage.Controls)) return End("stale_image");
            awaitingImage=null;
        } else if(string.IsNullOrWhiteSpace(scene.ObservationId) || !observed.Add(scene.ObservationId))
            return End("stale_observation");
        if(scene.Image!=null && scene.Image.ObservationId!=scene.ObservationId) return End("stale_image");
        if(scene.Controls.Length>40 || scene.Controls.Select(x=>x.Index).Distinct().Count()!=scene.Controls.Length
            || scene.Controls.Any(x=>x.Index is <0 or >39 || string.IsNullOrWhiteSpace(x.Text)))
            return End("invalid_observation");
        return null;
    }

    Outcome? CollectAllowed(Report scene,List<(Target Node,Step Rule)> allowed)
    {
        string? named=plan.NamedTarget;
        var aliases=plan.Aliases;
        string? exact=mission.ExactSteps?[history.Count] ?? named;
        var byText=scene.Controls.ToLookup(x=>x.Text,StringComparer.Ordinal);
        foreach(var rule in mission.Allowed)
        {
            if(exact!=null && rule.Text!=exact) continue;
            if(aliases!=null && !aliases.Contains(rule.Text,StringComparer.OrdinalIgnoreCase)) continue;
            if(rule.After!=null && !history.Contains(rule.After)) continue;
            var nodes=byText[rule.Text].ToArray();
            if(nodes.Length>1) return End("ambiguous_label");
            if(nodes.Length==0 || history.Contains(rule.Text) || byText.Contains(rule.Expect)) continue;
            if(nodes[0].Role is "Button" or "button" || named==null && nodes[0].Role is ("Hyperlink" or "link"))
                allowed.Add((nodes[0],rule));
        }
        if(named!=null || aliases!=null) {
            string tier=aliases==null?"named":"semantic";
            if(scene.Partial) return End("incomplete_observation");
            if(allowed.Count>1 || aliases!=null && scene.Controls.Count(n=>aliases.Contains(n.Text,StringComparer.OrdinalIgnoreCase))>1)
                return End("ambiguous_label") with {Tier=tier,ImageUsed=false};
            if(allowed.Count!=1) return End("target_missing") with { Tier=tier,ImageUsed=false };
            return Select(scene,allowed.Single()) with {Tier=tier,ImageUsed=false};
        }
        if(allowed.Count==0) return End(scene.Partial?"incomplete_observation":"no_permitted_action");
        if(scene.Image==null && plan.NeedsImage)
            return scene.CanImage ? RequestImage(scene,"image_required") : End("image_required");
        if(plan.UsePixels || mission.FocusButtons) {
            if(scene.Partial || scene.Image==null || allowed.Count!=mission.Allowed.Length ||
               allowed.Any(a=>a.Node.Role is not ("Button" or "button")) ||
               scene.Controls.Count(n=>n.Role is "Button" or "button")!=allowed.Count)
                return End("incomplete_observation");
            if (scene.Image.Regions is not {Length:>0} regions || regions.Length!=allowed.Count ||
                allowed.Any(a=>regions.All(r=>r.Index!=a.Node.Index))) return End("missing_region");
            if(mission.FocusButtons) Preview=scene.Image.ButtonView();
        }
        return null;
    }

    Outcome SelectColor(Report scene,List<(Target Node,Step Rule)> allowed)
    {
        var sampling=Stopwatch.StartNew();
        int? match=ColorCheck.Match(mission.Goal,scene.Image!,allowed.Select(a=>a.Node.Index).ToArray(),colors,scene.WindowScope);
        if(Remaining==0) return End("timeout");
        var outcome=match is null or <0 ? End("color_unverified") : Select(scene,allowed.Single(a=>a.Node.Index==match));
        return outcome with {Tier="pixels",ImageUsed=true,ColorVerified=match>=0,PixelMs=sampling.ElapsedMilliseconds,
            ReusedRegions=colors.Reused,AnalyzedRegions=colors.Analyzed};
    }

    string? BuildPrompt(Frame? image,ref List<(Target Node,Step Rule)> allowed)
    {
        if (image is { Regions.Length:>0 } frame && ColorCheck.IsCommand(mission.Goal)) {
            var boxes=frame.Regions.ToDictionary(r=>r.Index);
            if (allowed.Any(a=>!boxes.ContainsKey(a.Node.Index))) return null;
            var size=frame.Size();
            allowed=allowed.OrderBy(a=>boxes[a.Node.Index].Y).ThenBy(a=>boxes[a.Node.Index].X).ToList();
            // Keep labels in the image. Present physical regions independently of label order.
            return JsonSerializer.Serialize(new {
                goal=mission.Goal,summary=mission.Summary,
                instruction="只看底色，忽略按钮文字和印刷数字。没有唯一匹配时选0。选项按先上后下、同一行从左到右排列，坐标为中心百分比。",
                options=allowed.Select((a,i)=>{
                    var r=boxes[a.Node.Index];
                    return new {choice=i+1,x=(2*r.X+r.Width)*50/size.Width,y=(2*r.Y+r.Height)*50/size.Height};
                })
            },Wire.Json);
        }
        if(image==null && mission.MaxSteps==1 && allowed.All(a=>a.Rule.Expect==mission.DoneWhen))
            return JsonSerializer.Serialize(new {
                goal=mission.Goal,summary=mission.Summary,done_when=mission.DoneWhen,
                options=allowed.Select((a,i)=>new{choice=i+1,button=a.Rule.Text})
            },Wire.Json);
        return JsonSerializer.Serialize(new {
            goal=mission.Goal,summary=mission.Summary,done_when=mission.DoneWhen,completed=history,
            options=allowed.Select((a,i)=>new{choice=i+1,button=a.Rule.Text,result=a.Rule.Expect})
        },Wire.Json);
    }

    async Task<Outcome> AskModel(Report scene,List<(Target Node,Step Rule)> allowed,
        Func<string,int,CancellationToken,Task<int>> choose,CancellationToken ct)
    {
        int before=allowed.Count;
        if(plan.FilterText && scene.Image==null) {
            if(scene.Partial) return End("incomplete_observation");
            allowed=Intent.Filter(mission.Goal,allowed,scene.Controls,out bool ambiguous);
            if (ambiguous) return End("ambiguous_label") with {Tier="filtered",CandidatesBefore=before,CandidatesAfter=allowed.Count};
            if (allowed.Count==0) return End("target_missing") with {Tier="filtered",CandidatesBefore=before,CandidatesAfter=0};
        }
        string? prompt=BuildPrompt(Preview ?? scene.Image,ref allowed);
        if(prompt==null) return End("missing_region");
        using var timeout=CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeout.CancelAfter(Remaining);
        int id;
        var decision=Stopwatch.StartNew();
        try {
            id=await choose(prompt,allowed.Count,timeout.Token);
            timeout.Token.ThrowIfCancellationRequested();
        } catch(OperationCanceledException) when(!ct.IsCancellationRequested) {
            return End("timeout") with {DecisionMs=decision.ElapsedMilliseconds};
        } catch(Exception e) when(!ct.IsCancellationRequested) {
            return End(e.Message) with {DecisionMs=decision.ElapsedMilliseconds};
        }
        decision.Stop();
        if(id==0 && scene.CanImage && scene.Image==null && Remaining>0)
            return RequestImage(scene,"uncertain",decision.ElapsedMilliseconds);
        if(id<1 || id>allowed.Count)
            return End(id==0?"uncertain":"invalid_decision") with {DecisionMs=decision.ElapsedMilliseconds};
        var candidate=allowed[id-1];
        int? colorIndex=scene.Image==null ? null :
            ColorCheck.Match(mission.Goal,scene.Image,allowed.Select(a=>a.Node.Index).ToArray());
        if (colorIndex.HasValue && colorIndex!=candidate.Node.Index)
            return End(colorIndex<0 ? "color_unverified" : "color_mismatch") with {
                DecisionMs=decision.ElapsedMilliseconds,ProposedIndex=candidate.Node.Index,ColorVerified=false
            };
        if (Remaining==0) return End("timeout") with {DecisionMs=decision.ElapsedMilliseconds};
        return Select(scene,candidate) with {
            DecisionMs=decision.ElapsedMilliseconds,ColorVerified=colorIndex.HasValue ? true : null,
            CandidatesBefore=before,CandidatesAfter=allowed.Count
        };
    }
}
