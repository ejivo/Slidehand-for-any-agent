using System.Diagnostics;
using System.Text;
using System.Text.Json;

static class Wire
{
    public static readonly JsonSerializerOptions Json=new() {
        PropertyNamingPolicy=JsonNamingPolicy.SnakeCaseLower,
        DefaultIgnoreCondition=System.Text.Json.Serialization.JsonIgnoreCondition.WhenWritingNull,
        UnmappedMemberHandling=System.Text.Json.Serialization.JsonUnmappedMemberHandling.Disallow,
        Encoder=System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping
    };
    public static void Print(object value) => Console.WriteLine(JsonSerializer.Serialize(value,Json));

    static async Task<int> Main(string[] args)
    {
        Console.InputEncoding=Console.OutputEncoding=new UTF8Encoding(false);
        using var stop=new CancellationTokenSource();
        Console.CancelKeyPress+=(_,e)=>{e.Cancel=true;stop.Cancel();};
        var ct=stop.Token;
        try {
            if(args.Length==0 || args[0]=="--help") {
                Console.WriteLine("slidehand-ai doctor | demo | serve | serve-task | model-status | model-unload | test");
                return 0;
            }
            if(args is ["test"]) return await Checks.Run(ct);
            if(args is ["model-host"]) return await ModelPool.Host(ct);
            if(args is not (["demo"] or ["serve"] or ["serve-task"] or ["doctor"] or ["model-status"] or ["model-unload"]))
                throw new Exception("invalid_command");
            ExecutionPlan? prepared=null;
            if(args is ["serve-task"]) {
                var line=await Console.In.ReadLineAsync(ct) ?? throw new InvalidDataException("missing_task");
                if(line.Length>65536) throw new InvalidDataException("request_too_large");
                prepared=JsonSerializer.Deserialize<Mission>(line,Json)?.Compile() ?? throw new InvalidDataException("invalid_task");
                if(prepared.RulesOnly) {
                    await Serve(null,new(false),ct,prepared);
                    return 0;
                }
            }
            if(!File.Exists("config.json") && File.Exists(Path.Combine(AppContext.BaseDirectory,"config.json")))
                Directory.SetCurrentDirectory(AppContext.BaseDirectory);
            if(args[0] is "model-status" or "model-unload") {
                Print(await ModelPool.Control(args[0]=="model-status"?"status":"unload",ct));
                return 0;
            }
            if (!File.Exists("config.json")) throw new InvalidDataException("config_required");
            var cfg=Config.Load("config.json");
            if(args is ["doctor"]) {
                bool runtime=File.Exists("runtime/b13895/llama-server.exe");
                Print(new {ok=runtime,protocol=1,runtime,model=Path.GetFileName(cfg.Model),
                    projector=Path.GetFileName(cfg.Mmproj),vision_configured=cfg.Mmproj!=null,
                    size=new FileInfo(cfg.Model).Length,cfg.Device,cfg.Reasoning,cfg.MaxReasoningTokens,cfg.MaxOutputTokens});
                return runtime?0:1;
            }
            if(args[0]=="demo") {
                using var job=new Children();
                using var demo=new Backend(job,cfg);
                await demo.Ready(ct);
                await WarmUp(demo,ct);
                return await Checks.Demo(demo,ct);
            }
            var model=new ModelPool(cfg);
            await Serve(model,await model.Prepare(ct),ct,prepared);
            return 0;
        } catch(Exception e) {
            Print(new {ok=false,error=e.Message});return 1;
        }
    }
    internal static async Task WarmUp(Backend model,CancellationToken ct)
    {
        // Exercise the normal prompt and schema without sending any action to Lab.
        var loop=new Coordinator(new Mission("在演示目录中打开示例，查看说明。",
            "这是虚拟目录。示例、说明和帮助为不同项目。先进入示例，再阅读其说明。此请求不操作真实窗口。",
            [new("查看帮助","帮助内容"),new("打开示例","阅读说明"),new("返回目录","目录概览"),
             new("阅读说明","说明正文","示例说明","打开示例")],"说明正文",TimeoutMs:90000));
        var scene=new Report("warmup",[new(0,"Button","查看帮助"),new(1,"Button","打开示例"),new(2,"Hyperlink","返回目录")]);
        var frame=model.Vision ? Frame.Sample() : null;
        var reply=await loop.Next(scene,(prompt,count,token)=>model.Choose(prompt,count,frame,token),ct);
        if(reply.Request==null && reply.Reason!="uncertain")
            throw new InvalidOperationException("warmup_failed_"+reply.Reason);
    }
    static async Task Serve(ModelPool? model,ModelPool.Reply ready,CancellationToken ct,ExecutionPlan? prepared)
    {
        bool canImage=model?.Vision ?? prepared?.UsePixels==true;
        Print(new {status="ready",protocol=1,ready.ReadyMs,ready.WarmupMs,vision=canImage,model_loaded=ready.Loaded,
            model_reused=ready.Reused,model_pid=ready.Pid,integrity_sid=ModelPool.Integrity,idle_timeout_s=ModelPool.IdleSeconds});
        Coordinator? loop=null;
        var colors=new ColorHistory();
        while(await Console.In.ReadLineAsync(ct) is string line)
        {
            try {
                if(line.Length>65536+Frame.MaxEncoded) throw new InvalidDataException("request_too_large");
                using var doc=JsonDocument.Parse(line);
                var req=doc.RootElement;
                var container=req.TryGetProperty("scan",out var scan) ? scan : req;
                if(line.Length>65536 && (!container.TryGetProperty("image",out var img) || !img.TryGetProperty("data",out var bytes) ||
                    line.Length - (bytes.GetString()?.Length ?? 0)>65536))
                    throw new InvalidDataException("request_too_large");
                Report? supplement=null;
                switch(req.GetProperty("op").GetString()){
                    case "stop": return;
                    case "cancel": loop=null; Print(new{status="cancelled"}); continue;
                    case "begin" when loop==null:
                        if(prepared!=null && req.TryGetProperty("task",out _)) throw new InvalidDataException("task_already_bound");
                        var plan=prepared ?? req.GetProperty("task").Deserialize<Mission>(Json)?.Compile()
                            ?? throw new InvalidDataException("invalid_task");
                        loop=new(plan,colors);
                        break;
                    case "image" when loop!=null:
                        supplement=loop.AttachImage(req.GetProperty("image"));
                        break;
                    case "result" when loop!=null:
                        var end=loop.Accept(req.GetProperty("receipt"));
                        if(end!=null){ Print(end); loop=null; continue; }
                        break;
                    default: throw new Exception("invalid_sequence");
                }
                var scene=supplement ?? Report.Read(req.GetProperty("scan"));
                if(scene.Image!=null && !canImage) throw new InvalidDataException("vision_unavailable");
                if(!canImage) scene=scene with {CanImage=false};
                var response=await loop.Next(scene,
                    (prompt,count,token)=>model==null ? throw new InvalidOperationException("model_required") :
                        model.Choose(prompt,count,loop.Preview ?? scene.Image,token,scene.CanImage),ct);
                Print(response.DecisionMs==null || model==null ? response : response with {
                    CompletionTokens=model.Last.CompletionTokens,PromptMs=model.Last.PromptMs,GenerationMs=model.Last.GenerationMs,
                    ImageUsed=scene.Image!=null,Tier=scene.Image!=null ? "vision" : model.Last.Reviewed ? "text_low" : "text"
                });
                if(response.Request==null && response.Status!="need_image") loop=null;
            } catch(Exception e) when(!ct.IsCancellationRequested) {
                Print(loop?.End(e.Message) ?? new Outcome("handoff",e.Message,0));
                loop=null;
            }
        }
    }
}
