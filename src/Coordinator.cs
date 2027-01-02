using System.Diagnostics;
using System.Text.Json;

record Step(string Text, string Expect, string? ExpectTitle=null, string? After=null);
record Mission(string Goal, string Summary, Step[] Allowed, string DoneWhen,
               int MaxSteps=8, int TimeoutMs=60000)
{
    public void Validate()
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
    }
}

record Target(int Index, string Role, string Text);
record Report(string ObservationId, Target[] Controls, bool Partial=false)
{
    public static Report Read(JsonElement raw)
    {
        if(!raw.GetProperty("ok").GetBoolean()) throw Failure(raw);
        var nodes=raw.GetProperty("controls").EnumerateArray()
            .Select(r=>new Target(r[0].GetInt32(),r[1].GetString()!,r[2].GetString()!)).ToArray();
        return new Report(raw.GetProperty("observation_id").GetString()!,nodes,
            raw.TryGetProperty("partial",out var p) && p.GetBoolean());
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
               long? DecisionMs=null,int? CompletionTokens=null,double? PromptMs=null,double? GenerationMs=null);

sealed class Coordinator
{
    readonly Mission mission;
    readonly Stopwatch clock=Stopwatch.StartNew();
    readonly HashSet<string> observed=[];
    readonly List<string> history=[];
    Dispatch? pending;
    bool stopped;

    public Coordinator(Mission task) { task.Validate(); mission=task; }
    public int Remaining => Math.Max(0,mission.TimeoutMs-(int)clock.ElapsedMilliseconds);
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
        if(stopped || pending!=null) return End("receipt_required");
        if(Remaining==0) return End("timeout");
        if(string.IsNullOrWhiteSpace(scene.ObservationId) || !observed.Add(scene.ObservationId))
            return End("stale_observation");
        if(scene.Controls.Length>40 || scene.Controls.Select(x=>x.Index).Distinct().Count()!=scene.Controls.Length
            || scene.Controls.Any(x=>x.Index is <0 or >39 || string.IsNullOrWhiteSpace(x.Text)))
            return End("invalid_observation");
        var allowed=new List<(Target Node, Step Rule)>();
        foreach(var rule in mission.Allowed)
        {
            if(rule.After!=null && !history.Contains(rule.After)) continue;
            var nodes=scene.Controls.Where(x=>x.Text==rule.Text).ToArray();
            if(nodes.Length>1) return End("ambiguous_label");
            if(nodes.Length==0 || history.Contains(rule.Text) || scene.Controls.Any(x=>x.Text==rule.Expect)) continue;
            if(nodes[0].Role is "Button" or "Hyperlink" or "button" or "link") allowed.Add((nodes[0],rule));
        }
        if(allowed.Count==0) return End(scene.Partial?"incomplete_observation":"no_permitted_action");
        string prompt=JsonSerializer.Serialize(new {
            goal=mission.Goal,summary=mission.Summary,done_when=mission.DoneWhen,completed=history,
            options=allowed.Select((a,i)=>new{choice=i+1,button=a.Rule.Text,result=a.Rule.Expect})
        },Wire.Json);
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
        if(id<1 || id>allowed.Count)
            return End(id==0?"uncertain":"invalid_decision") with {DecisionMs=decision.ElapsedMilliseconds};
        var (node,ruleSelected)=allowed[id-1];
        pending=new(scene.ObservationId,node.Index,node.Text,ruleSelected.Expect,ruleSelected.ExpectTitle);
        return new("dispatch","selected",history.Count,pending,decision.ElapsedMilliseconds);
    }
}
