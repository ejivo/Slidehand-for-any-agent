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
        var adaptive=new Config("sample.gguf",Reasoning:"auto",MaxReasoningTokens:128);
        Require(Backend.ReviewBudget(adaptive,2,200)==24 &&
            Backend.ReviewBudget(adaptive,5,800)==48 &&
            Backend.ReviewBudget(adaptive,12,1600)==96 &&
            Backend.ReviewBudget(adaptive with {MaxReasoningTokens=12},8,2000)==12 &&
            Backend.ReviewBudget(adaptive with {Reasoning="low"},1,150)==128,"review_budget");
        await CheckStages(ct);
        await CheckColorRouting(ct);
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
    static async Task CheckStages(CancellationToken ct)
    {
        static Task<int> Never(string _,int n,CancellationToken token) => throw new InvalidOperationException("unexpected_model_call");
        static Task<int> Unsure(string _,int n,CancellationToken token) => Task.FromResult(0);
        var task=TaskSpec() with {ExactSteps=["查看天气","七天预报"]};
        var c=new Coordinator(task);
        Require(await c.Next(Home(),Never,ct) is {Tier:"exact",Request.Index:7,DecisionMs:null},"exact");
        Require(c.Accept(Ok("七天预报"))==null,"exact_ack");
        Require(await c.Next(Weather(),Never,ct) is {Tier:"exact",Request.Index:0},"exact_next");
        Require(c.Accept(Ok("预报详情")) is {Status:"done",Completed:2},"exact_done");
        c=new(task);
        Require((await c.Next(Home() with {Partial=true},Never,ct)).Reason=="incomplete_observation","exact_partial");
        c=new(task);
        Require((await c.Next(Home() with {Controls=[new(1,"Button","查看天气"),new(2,"Button","查看天气")]},Never,ct)).Reason=="ambiguous_label","exact_ambiguous");
        c=new(task);
        Require((await c.Next(Weather(),Never,ct)).Request==null,"exact_missing");
        try {
            _=new Coordinator(task with {ExactSteps=["不存在"]});
            throw new InvalidOperationException("unexpected_exact");
        } catch(InvalidDataException e) when(e.Message=="invalid_exact_steps") {}
        c=new(TaskSpec());
        var report=Home() with {CanImage=true};
        Require(await c.Next(report,Unsure,ct) is {Status:"need_image",Request:null,ObservationId:"p1"},"escalate");
        var image=JsonSerializer.SerializeToElement(Frame.Sample() with {ObservationId="p1"},Wire.Json);
        Require(await c.Next(c.AttachImage(image),Unsure,ct) is {Status:"handoff",Reason:"uncertain"},"no_retry");
        c=new(TaskSpec() with {Goal="点击蓝色按钮"});
        Require(await c.Next(report,Never,ct) is {Status:"need_image",DecisionMs:null},"visual_hint");
        Require(await c.Next(c.AttachImage(image),(_,_,_)=>Task.FromResult(2),ct) is {Request.Index:7},"visual_target");
        c=new(TaskSpec() with {RequireImage=true});
        Require((await c.Next(Home(),Never,ct)).Reason=="image_required","missing_image");
        c=new(TaskSpec());
        await c.Next(report,Unsure,ct);
        Require((await c.Next(Weather(),Never,ct)).Reason=="stale_image","changed_target");
        var colorTask=TaskSpec() with {Goal="点击背景为蓝色的按钮。",RequireImage=true};
        var tiles=Frame.Sample() with {ObservationId="p1",Regions=[new(4,6,6,52,52),new(7,70,6,52,52)]};
        var pictured=Home() with {Image=tiles};
        c=new(colorTask);
        Require(await c.Next(pictured,(_,_,_)=>Task.FromResult(2),ct)
            is {Reason:"color_mismatch",ProposedIndex:7,Request:null,ColorVerified:false},"wrong_color_blocked");
        c=new(colorTask);
        Require(await c.Next(pictured,(_,_,_)=>Task.FromResult(1),ct)
            is {Request.Index:4,ColorVerified:true},"correct_color");
        Require(ColorCheck.Match("点击背景为蓝色的按钮。",tiles with {Regions=null},[4,7])==-1,"missing_color_boxes");
        Require(ColorCheck.Match("点击背景为绿色的按钮。",tiles,[4,7])==-1,"no_such_color");
        Require(ColorCheck.Match("不要点击背景为蓝色的按钮。",tiles,[4,7])==null,"negative_color");
        Require(ColorCheck.Match("点击写着蓝色的按钮。",tiles,[4,7])==null,"label_not_background");
        var pixels=new Mission("点击背景为蓝色的按钮。","",[new("返回","完成"),new("查看天气","完成")],
            "完成",MaxSteps:1,RequireImage:true,PixelOnly:true);
        c=new(pixels);
        Require(await c.Next(pictured,Never,ct) is {Tier:"pixels",Request.Index:4,DecisionMs:null,
            PixelMs:>=0,ImageUsed:true,ColorVerified:true},"pixel_selected");
        Require(c.Accept(Ok("完成")) is {Status:"done",Completed:1},"pixel_ack");
        var auto=pixels with {PixelOnly=false,RequireImage=false};
        var history=new ColorHistory();
        var scoped=pictured with {WindowScope="session-A:window-4"};
        Require(await new Coordinator(auto,history).Next(scoped,Never,ct) is
            {Request.Index:4,ReusedRegions:0,AnalyzedRegions:2},"initial_samples");
        Require(await new Coordinator(auto,history).Next(scoped,Never,ct) is
            {Request.Index:4,ReusedRegions:2,AnalyzedRegions:0},"unchanged_samples");
        Require(await new Coordinator(auto,history).Next(scoped with {WindowScope="session-B:window-4"},Never,ct) is
            {Request.Index:4,ReusedRegions:0,AnalyzedRegions:2},"window_partition");
        using(var stream=new MemoryStream(Convert.FromBase64String(tiles.Data)))
        using(var changed=new System.Drawing.Bitmap(stream))
        using(var output=new MemoryStream()) {
            using(var g=System.Drawing.Graphics.FromImage(changed))
                g.FillRectangle(System.Drawing.Brushes.Blue,70,6,52,52);
            changed.Save(output,System.Drawing.Imaging.ImageFormat.Png);
            var altered=tiles with {Data=Convert.ToBase64String(output.ToArray()),ObservationId="p2"};
            Require(await new Coordinator(auto,history).Next(scoped with {ObservationId="p2",Image=altered,WindowScope="session-B:window-4"},Never,ct)
                is {Request:null,Reason:"color_unverified",ReusedRegions:1,AnalyzedRegions:1},"changed_sample_blocks");
        }
        var sort=auto with {Goal="按时间从最近到最早排序",Allowed=[new("时间升序","完成"),new("时间降序","完成")]};
        var choices=new Report("m1",[new(4,"Button","时间升序"),new(8,"Button","时间降序")]);
        Require(await new Coordinator(sort).Next(choices,Never,ct) is {Request.Index:8,Tier:"semantic"},"descending");
        Require(await new Coordinator(sort with {Goal="最早优先"}).Next(choices,Never,ct)
            is {Request.Index:4,Tier:"semantic"},"ascending");
        Require(await new Coordinator(sort).Next(choices with {Controls=[..choices.Controls,new(9,"Button","最新优先")]},Never,ct)
            is {Reason:"ambiguous_label",Request:null},"semantic_duplicates");
        Require(Intent.Match("不要按时间降序")==null && Intent.Match("全选然后删除")==null,"compound_not_an_alias");
        Require(Intent.Match("请打开显示器的亮度设置。")?.Contains("显示器亮度")==true &&
            Intent.Match("打开麦克风的音量设置")?.Contains("扬声器音量")==false &&
            Intent.Match("打开耳机的音量设置后调大")==null,"device_and_property");
        var records=new[]{"查看记录 20","查看记录 200","查看记录 2","查看记录 21","查看记录 201"};
        var rows=new Report("m2",records.Select((label,i)=>new Target(i+8,"Button",label)).ToArray());
        var numbered=auto with {Goal="查看编号为 21 的记录",Allowed=records.Select(x=>new Step(x,"完成")).ToArray()};
        Require(await new Coordinator(numbered).Next(rows,(_,n,_)=>Task.FromResult(n),ct)
            is {Request.Index:11,CandidatesBefore:5,CandidatesAfter:1},"record_id_mapping");
        Require(await new Coordinator(numbered with {Goal="查看编号为 22 的记录"}).Next(rows,Never,ct)
            is {Request:null,Reason:"target_missing"},"record_missing");
        Require(await new Coordinator(numbered).Next(rows with {Controls=[..rows.Controls,new(2,"Button","打开记录 21")]},Never,ct)
            is {Request:null,Reason:"ambiguous_label"},"record_ambiguous");
        foreach(string text in new[]{"删除记录 21","查看记录 021","查看记录 21-22","查看记录 21A"}) {
            var only=numbered with {Allowed=[new(text,"完成")]};
            Require(await new Coordinator(only).Next(new("m3",[new(0,"Button",text)]),Never,ct)
                is {Request:null,Reason:"target_missing"},"record_not_equivalent");
        }
        c=new(auto);
        Require(await c.Next(pictured,Never,ct) is {Tier:"pixels",Request.Index:4,DecisionMs:null},"auto_color");
        c=new(auto with {VerifyWithModel=true});
        Require(await c.Next(pictured,Unsure,ct) is {Reason:"uncertain",DecisionMs:>=0},"force_model");
        var focus=auto with {FocusButtons=true,RequireImage=true};
        c=new(focus);
        Require(await c.Next(pictured,(_,_,_)=>Task.FromResult(1),ct) is {Request.Index:4,ColorVerified:true}
            && c.Preview is {ObservationId:"p1",Regions.Length:2} && c.Preview.Size().Width<tiles.Size().Width &&
            c.Preview.Regions.Select(r=>r.Index).SequenceEqual(new[]{4,7}),"focus_preserves_mapping");
        c=new(focus);
        Require(await c.Next(pictured,(_,_,_)=>Task.FromResult(2),ct)
            is {Reason:"color_mismatch",Request:null,ProposedIndex:7},"focused_mismatch");
        c=new(focus);
        Require(await c.Next(pictured with {Image=tiles with {Regions=null}},Never,ct)
            is {Reason:"missing_region",Request:null},"focused_no_regions");
        foreach(var badFocus in new[]{focus with {Goal="点击背景为蓝色并标有开始的按钮。"},
            focus with {RequireImage=false},focus with {Summary="不要点击返回。"}}) {
            try {
                _=new Coordinator(badFocus);
                throw new InvalidOperationException("unexpected_focus_task");
            } catch(InvalidDataException e) when(e.Message=="invalid_focus_task") {}
        }
        c=new(auto with {Summary="只在返回可用时操作。"});
        Require(await c.Next(pictured,Unsure,ct) is {Reason:"uncertain",DecisionMs:>=0},"conditional_color");
        var label=auto with {Goal="点击“查看天气”按钮。"};
        Require(label.Compile().RulesOnly && auto.Compile().RulesOnly && task.Compile().RulesOnly && !focus.Compile().RulesOnly &&
            !(auto with {VerifyWithModel=true}).Compile().RulesOnly && !(auto with {Summary="有限制"}).Compile().RulesOnly &&
            !(label with {RequireImage=true}).Compile().RulesOnly && !TaskSpec().Compile().RulesOnly,"model_route");
        c=new(label);
        Require(await c.Next(Home(),Never,ct) is {Tier:"named",Request.Index:7,DecisionMs:null},"named");
        Require(c.Accept(Ok("完成")) is {Status:"done"},"named_ack");
        foreach (var invalid in new[]{Home() with {Partial=true},Home() with {Controls=[new(7,"Hyperlink","查看天气")]},
            Home() with {Controls=[new(7,"Button","查看天气"),new(4,"Button","查看天气")]},
            Home() with {Controls=[new(7,"Button","查看天气1"),new(4,"Button","返回")]}}) {
            c=new(label);
            Require(await c.Next(invalid,Never,ct) is {Status:"handoff",Request:null,DecisionMs:null},"named_reject");
        }
        c=new(label with {Goal="点击“查看天气”按钮，然后返回。"});
        Require(await c.Next(Home(),Unsure,ct) is {Reason:"uncertain",DecisionMs:>=0},"named_compound");
        c=new(label with {RequireImage=true});
        Require((await c.Next(Home(),Never,ct)).Reason=="image_required","named_need_image");
        c=new(label with {Goal="点击“天气”按钮。"});
        Require(await c.Next(Home(),Never,ct) is {Reason:"target_missing",Request:null},"named_missing");
        c=new(pixels);
        await c.Next(pictured,Never,ct);
        Require(c.Accept(Ok("错误")) is {Reason:"outcome_unknown"},"pixel_wrong_receipt");
        c=new(pixels);
        await c.Next(pictured,Never,ct);
        Require((await c.Next(pictured,Never,ct)).Reason=="receipt_required","pixel_missing_receipt");
        c=new(pixels with {Goal="点击背景为绿色的按钮。"});
        Require(await c.Next(pictured,Never,ct) is {Tier:"pixels",Reason:"color_unverified",Request:null,
            DecisionMs:null,ColorVerified:false},"pixel_absent");
        foreach (var incomplete in new[]{pictured with {Partial=true},pictured with {Controls=[Home().Controls[0]]},
            pictured with {Controls=[.. Home().Controls,new(9,"Button","其他")]},
            pictured with {Image=tiles with {Regions=[new(4,6,6,52,52),new(7,56,6,64,52)]}},
            pictured with {Controls=[new(4,"Hyperlink","返回"),new(7,"Button","查看天气")]},
            pictured with {Image=null},pictured with {Image=tiles with {Regions=[new(4,6,6,52,52)]}},
            pictured with {Image=tiles with {Regions=[new(4,6,6,25,52),new(7,33,6,25,52)]}}}) {
            c=new(pixels);
            Require(await c.Next(incomplete,Never,ct) is {Status:"handoff",Request:null,DecisionMs:null},"pixel_handoff");
        }
        foreach (var invalid in new[]{pixels with {Goal="点击背景为蓝色且文字为返回的按钮。"},
            pixels with {Goal="不要点击背景为蓝色的按钮。"},pixels with {MaxSteps=2},pixels with {RequireImage=false},
            pixels with {Summary="仅读取"},pixels with {ExactSteps=["返回"]},
            pixels with {Allowed=[new("返回","完成"),new("查看天气","完成",After:"返回")]}}) {
            try {
                _=new Coordinator(invalid);
                throw new InvalidOperationException("unexpected_pixel_task");
            } catch (InvalidDataException e) when(e.Message=="invalid_pixel_task") {}
        }
    }
    static async Task CheckColorRouting(CancellationToken ct)
    {
        foreach (string color in new[]{"红","橙","黄","绿","青","蓝","紫","白","黑","灰","粉红"}) {
            var mission=TaskSpec() with {Goal=$"请选择底色为{color}色的按钮。"};
            Require(mission.Compile().NeedsImage && ColorCheck.IsCommand(mission.Goal),"color_requires_image_"+color);
        }
        Require(ColorCheck.IsCommand("Click the button with an orange background."),"english_background");
        var sample=Frame.Sample() with {ObservationId="p1"};
        foreach (int count in new[]{4,8,12,16}) {
            var controls=Enumerable.Range(0,count).Select(i=>new Target(i,"Button",$"干扰项{i}")).ToArray();
            var rules=controls.Reverse().Select(n=>new Step(n.Text,"完成")).ToArray();
            var regions=controls.Select(n=>new ImageRegion(n.Index,n.Index%4*32,n.Index/4*16,32,16)).ToArray();
            var c=new Coordinator(new Mission("点击填充色是紫色的按钮。","",rules,"完成"));
            var scene=new Report("p1",controls,CanImage:true);
            Require(await c.Next(scene,(_,_,_)=>Task.FromResult(0),ct) is {Status:"need_image",DecisionMs:null},"color_image_request");
            var frame=sample with {Regions=regions};
            var pictured=c.AttachImage(JsonSerializer.SerializeToElement(frame,Wire.Json));
            string seen="";
            var result=await c.Next(pictured,(prompt,_,_)=>{ seen=prompt; return Task.FromResult(0); },ct);
            using var doc=JsonDocument.Parse(seen);
            var options=doc.RootElement.GetProperty("options").EnumerateArray().ToArray();
            Require(result.Reason=="uncertain" && options.Length==count && options.Select((option,i)=>
                option.GetProperty("choice").GetInt32()==i+1 && !option.TryGetProperty("button",out _) &&
                option.GetProperty("x").GetInt32()==12+i%4*25 && option.GetProperty("y").GetInt32()==12+i/4*25
            ).All(ok=>ok),"color_coordinate_order_"+count);
        }
        var image=sample with {Regions=[new(4,70,6,52,52),new(7,6,6,52,52)]};
        foreach (string goal in new[]{"不要点击背景为蓝色的按钮。","点击文字为“背景”的按钮。",
            "点击背景为蓝色且文字为返回的按钮。","Click the button with a red background and a blue icon."}) {
            var c=new Coordinator(TaskSpec() with {Goal=goal});
            string seen="";
            var result=await c.Next(Home() with {Image=image},(prompt,_,_)=>{ seen=prompt; return Task.FromResult(0); },ct);
            using var doc=JsonDocument.Parse(seen);
            var root=doc.RootElement;
            Require(result.Reason=="uncertain" && !ColorCheck.IsCommand(goal) && !root.TryGetProperty("instruction",out _)
                && root.GetProperty("goal").GetString()==goal &&
                root.GetProperty("options")[0].GetProperty("button").GetString()=="返回","keep_label_conditions");
        }
    }
}
