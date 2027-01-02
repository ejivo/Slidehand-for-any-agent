using System.Diagnostics;
using System.Text.Json;
static class Checks
{
    static Mission TaskSpec() => new("打开深圳的七天预报","当前在深圳首页，先查看天气，再选七天。",
        [new("返回","上一页"),new("查看天气","七天预报"),new("七天预报","预报详情")],"预报详情");
    static Report Home() => new("p1",[new(4,"Button","返回"), new(7,"Button","查看天气")]);
    static Report Weather() => new("p2",[new(0,"Button","七天预报"), new(2,"Button","返回")]);
    static JsonElement Ok(string label) => JsonSerializer.SerializeToElement(new {ok=true,verified=true,label});
    static void Require(bool test,string reason)
    {
        if(!test) throw new InvalidDataException("failed_"+reason);
    }
    public static async Task<int> Demo(Backend model,CancellationToken ct)
    {
        var active=Stopwatch.StartNew();
        var loop=new Coordinator(TaskSpec());
        var step=await loop.Next(Home(),model.Choose,ct);
        long? first=step.DecisionMs;
        Wire.Print(step);
        Require(step.Request?.Index==7,"home_selection");
        Require(loop.Accept(Ok("七天预报"))==null,"receipt");
        step=await loop.Next(Weather(),model.Choose,ct);
        Wire.Print(step);
        Require(step.Request?.Index==0,"forecast_selection");
        var result=loop.Accept(Ok("预报详情"))!;
        Wire.Print(new {result.Status,result.Reason,result.Completed,
            timing=new {active_ms=active.ElapsedMilliseconds,decisions_ms=new[]{first,step.DecisionMs}}});
        Require(result.Status=="done" && result.Completed==2,"completion");
        return 0;
    }

    public static async Task<int> Run(CancellationToken ct)
    {
        static Task<int> Select(string _,int count,CancellationToken ct)=>Task.FromResult(2);
        static async Task<Coordinator> Started(CancellationToken ct)
        {
            var c=new Coordinator(TaskSpec());
            Require((await c.Next(Home(),Select,ct)).Request?.Index==7,"selection");
            return c;
        }
        var loop=await Started(ct);
        Require((await loop.Next(Weather(),Select,ct)).Reason=="receipt_required","without_receipt");
        loop=await Started(ct);
        Require(loop.Accept(Ok("错误"))?.Reason=="outcome_unknown","wrong_receipt");
        loop=await Started(ct);
        Require(loop.Accept(Ok("七天预报"))==null,"ack");
        Require((await loop.Next(Home(),Select,ct)).Reason=="stale_observation","stale");
        loop=new(TaskSpec());
        Require((await loop.Next(new("a",[new(0,"Button","返回"),new(1,"Button","返回")]),Select,ct)).Reason=="ambiguous_label","duplicate");
        loop=new(TaskSpec());
        Require((await loop.Next(Home(),(_,_,_)=>Task.FromResult(999),ct)).Reason=="invalid_decision","out_of_bounds");
        loop=new(TaskSpec());
        Require(await loop.Next(Home(),(_,_,_)=>Task.FromResult(0),ct) is {Reason:"uncertain",DecisionMs:>=0},"handoff");
        loop=new(TaskSpec());
        Require(await loop.Next(Home(),(_,_,_)=>throw new IOException("runtime_disconnected"),ct)
            is {Reason:"runtime_disconnected",DecisionMs:>=0,Request:null},"disconnect");
        loop=new(TaskSpec());
        Require(await loop.Next(new("b",[new(0,"Button","其他")]),Select,ct) is {Request:null,DecisionMs:null},"unknown");
        loop=new(TaskSpec() with {MaxSteps=1});
        await loop.Next(Home(),Select,ct);
        Require(loop.Accept(Ok("七天预报"))?.Reason=="step_limit","budget");
        loop=await Started(ct);
        Require(loop.Accept(JsonSerializer.SerializeToElement(new {ok=false,error="user_cancelled"}))?.Reason=="user_cancelled","cancel");
        Wire.Print(new {ok=true,suite="coordinator"});
        return 0;
    }
}
