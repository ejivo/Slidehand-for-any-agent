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
                Console.WriteLine("slidehand-ai doctor | demo | serve | test");
                return 0;
            }
            if(args is ["test"]) return await Checks.Run(ct);
            if(args is not (["demo"] or ["serve"] or ["doctor"])) throw new Exception("invalid_command");
            if(!File.Exists("config.json") && File.Exists(Path.Combine(AppContext.BaseDirectory,"config.json")))
                Directory.SetCurrentDirectory(AppContext.BaseDirectory);
            if (!File.Exists("config.json")) throw new InvalidDataException("config_required");
            var cfg=Config.Load("config.json");
            if(args is ["doctor"]) {
                bool runtime=File.Exists("runtime/b13895/llama-server.exe");
                Print(new {ok=runtime,protocol=1,runtime,model=Path.GetFileName(cfg.Model),
                    size=new FileInfo(cfg.Model).Length,cfg.Device,cfg.Reasoning,cfg.MaxReasoningTokens,cfg.MaxOutputTokens});
                return runtime?0:1;
            }
            using var job=new Children();
            var sw=Stopwatch.StartNew();
            using var model=new Backend(job,cfg);
            await model.Ready(ct);
            var readyMs=sw.ElapsedMilliseconds;
            sw.Restart();
            await WarmUp(model,ct);
            var warmupMs=sw.ElapsedMilliseconds;
            if(args[0]=="demo") return await Checks.Demo(model,ct);
            await Serve(model,readyMs,warmupMs,ct);
            return 0;
        } catch(Exception e) {
            Print(new {ok=false,error=e.Message});return 1;
        }
    }
    static async Task WarmUp(Backend model,CancellationToken ct)
    {
        // Exercise the normal prompt and schema without sending any action to Lab.
        var loop=new Coordinator(new Mission("在演示目录中打开示例，查看说明。",
            "这是虚拟目录。示例、说明和帮助为不同项目。先进入示例，再阅读其说明。此请求不操作真实窗口。",
            [new("查看帮助","帮助内容"),new("打开示例","阅读说明"),new("返回目录","目录概览"),
             new("阅读说明","说明正文","示例说明","打开示例")],"说明正文",TimeoutMs:90000));
        var scene=new Report("warmup",[new(0,"Button","查看帮助"),new(1,"Button","打开示例"),new(2,"Hyperlink","返回目录")]);
        var reply=await loop.Next(scene,model.Choose,ct);
        if(reply.Request==null && reply.Reason!="uncertain")
            throw new InvalidOperationException("warmup_failed_"+reply.Reason);
    }
    static async Task Serve(Backend model,long readyMs,long warmupMs,CancellationToken ct)
    {
        Print(new {status="ready",protocol=1,ready_ms=readyMs,warmup_ms=warmupMs});
        Coordinator? loop=null;
        while(await Console.In.ReadLineAsync(ct) is string line)
        {
            try {
                if(line.Length>65536) throw new InvalidDataException("request_too_large");
                using var doc=JsonDocument.Parse(line);
                var req=doc.RootElement;
                switch(req.GetProperty("op").GetString()){
                    case "stop": return;
                    case "cancel": loop=null; Print(new{status="cancelled"}); continue;
                    case "begin" when loop==null:
                        loop=new(req.GetProperty("task").Deserialize<Mission>(Json) ?? throw new Exception("invalid_task"));
                        break;
                    case "result" when loop!=null:
                        var end=loop.Accept(req.GetProperty("receipt"));
                        if(end!=null){ Print(end); loop=null; continue; }
                        break;
                    default: throw new Exception("invalid_sequence");
                }
                var response=await loop.Next(Report.Read(req.GetProperty("scan")),model.Choose,ct);
                Print(response.DecisionMs==null ? response : response with {
                    CompletionTokens=model.CompletionTokens,PromptMs=model.PromptMs,GenerationMs=model.GenerationMs
                });
                if(response.Request==null) loop=null;
            } catch(Exception e) when(!ct.IsCancellationRequested) {
                Print(loop?.End(e.Message) ?? new Outcome("handoff",e.Message,0));
                loop=null;
            }
        }
    }
}
