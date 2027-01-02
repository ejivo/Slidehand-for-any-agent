using System.Buffers.Binary;
using System.Diagnostics;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Security.Principal;
using System.Text;
using System.Text.Json;
using Microsoft.Win32.SafeHandles;

// Only the inference runtime survives a command. The coordinator, allowed actions and receipts stay in the client.
sealed class ModelPool(Config config)
{
    public const int IdleSeconds=300;
    const int MaxPacket=Frame.MaxEncoded+256*1024;
    static readonly string Executable=Environment.ProcessPath!;
    public static readonly string Integrity=CurrentIntegrity();
    static readonly string PipeName=PoolName();
    static string PoolName() {
        using var me=WindowsIdentity.GetCurrent();
        using var process=Process.GetCurrentProcess();
        return "slidehand-ai-"+Digest(string.Join('|',me.User?.Value,process.SessionId,Integrity,
            Path.GetFullPath(AppContext.BaseDirectory).ToUpperInvariant(),
            Path.GetFullPath(Environment.CurrentDirectory).ToUpperInvariant()));
    }
    static string CurrentIntegrity() {
        using var me=WindowsIdentity.GetCurrent();
        return IntegrityOf(me.AccessToken);
    }
    static string IntegrityOf(SafeAccessTokenHandle token) {
        // TokenIntegrityLevel returns a TOKEN_MANDATORY_LABEL followed by its SID.
        var buffer=Marshal.AllocHGlobal(256);
        try {
            if (!GetTokenInformation(token,25,buffer,256,out _)) throw new IOException("model_identity_unavailable");
            return new SecurityIdentifier(Marshal.ReadIntPtr(buffer)).Value;
        } finally { Marshal.FreeHGlobal(buffer); }
    }
    static string Digest(string text)=>Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(text)))[..32];
    static string Fingerprint(Config cfg) {
        static string Stamp(string path) {
            var file=new FileInfo(path);
            return $"{file.Length}:{file.LastWriteTimeUtc.Ticks}";
        }
        return Digest(string.Join('|',typeof(ModelPool).Module.ModuleVersionId,JsonSerializer.Serialize(cfg,Wire.Json),
            Stamp(cfg.Model),cfg.Mmproj==null?"":Stamp(cfg.Mmproj)));
    }

    record Request(string Op,string Key,string? Prompt=null,int Count=0,Frame? Image=null,bool CanImage=false);
    internal record Reply(bool Loaded,int? Pid=null,long ReadyMs=0,long WarmupMs=0,bool Reused=false,
        int IdleSecondsLeft=0,int? Choice=null,int? CompletionTokens=null,double? PromptMs=null,
        double? GenerationMs=null,bool Reviewed=false,string? Error=null) {
        public string IntegritySid=>Integrity;
    }
    public bool Vision=>config.Mmproj!=null;
    public Reply Last {get;private set;}=new(false);
    readonly string fingerprint=Fingerprint(config);

    [DllImport("kernel32.dll")] static extern bool GetNamedPipeServerProcessId(SafePipeHandle pipe,out int id);
    [DllImport("kernel32.dll")] static extern bool GetNamedPipeClientProcessId(SafePipeHandle pipe,out int id);
    [DllImport("kernel32.dll",CharSet=CharSet.Unicode,SetLastError=true)]
    static extern bool WaitNamedPipeW(string name,int timeout);
    [DllImport("kernel32.dll")] static extern SafeProcessHandle OpenProcess(uint access,bool inherit,int id);
    [DllImport("advapi32.dll")] static extern bool OpenProcessToken(SafeProcessHandle process,uint access,out SafeAccessTokenHandle token);
    [DllImport("advapi32.dll")] static extern bool GetTokenInformation(SafeAccessTokenHandle token,int kind,IntPtr data,int size,out int length);

    static void CheckPeer(PipeStream pipe,bool server) {
        int id;
        if (!(server ? GetNamedPipeClientProcessId(pipe.SafePipeHandle,out id)
                     : GetNamedPipeServerProcessId(pipe.SafePipeHandle,out id)))
            throw new IOException("model_peer_missing");
        // Windows can run the apphost and dotnet at different integrity levels for the same account.
        using var handle=OpenProcess(0x1000,false,id);
        if(handle.IsInvalid || !OpenProcessToken(handle,8,out var token)) throw new IOException("model_peer_unavailable");
        using(token) {
            if (IntegrityOf(token)!=Integrity) throw new IOException("model_peer_mismatch");
        }
        using var owner=Process.GetProcessById(id);
        using var current=Process.GetCurrentProcess();
        var image=owner.MainModule?.FileName;
        string app=Path.Combine(AppContext.BaseDirectory,"slidehand-ai.exe");
        string installedDotnet=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),"dotnet","dotnet.exe");
        if (owner.SessionId!=current.SessionId ||
            !new[]{Executable,app,installedDotnet}.Contains(image,StringComparer.OrdinalIgnoreCase))
            throw new IOException("model_peer_mismatch");
    }
    static async Task Write<T>(Stream pipe,T value,CancellationToken ct) {
        byte[] data=JsonSerializer.SerializeToUtf8Bytes(value,Wire.Json);
        if (data.Length>MaxPacket) throw new InvalidDataException("request_too_large");
        await pipe.WriteAsync(BitConverter.GetBytes(data.Length),ct);
        await pipe.WriteAsync(data,ct);
    }
    static async Task<T> Read<T>(Stream pipe,CancellationToken ct) {
        var header=new byte[4];
        await pipe.ReadExactlyAsync(header,ct);
        int size=BinaryPrimitives.ReadInt32LittleEndian(header);
        if (size is <1 or >MaxPacket) throw new InvalidDataException("invalid_model_packet");
        var data=new byte[size];
        await pipe.ReadExactlyAsync(data,ct);
        return JsonSerializer.Deserialize<T>(data,Wire.Json) ?? throw new InvalidDataException("invalid_model_packet");
    }
    [DllImport("kernel32.dll")] static extern IntPtr GetStdHandle(int id);
    [DllImport("kernel32.dll")] static extern bool SetHandleInformation(IntPtr handle,uint mask,uint flags);
    static Process StartHost() {
        // The pool outlives this CLI. An inherited copy would keep the caller's pipeline open.
        foreach(int id in new[]{-10,-11,-12}) {
            var handle=GetStdHandle(id);
            if(handle!=0 && handle!=-1) SetHandleInformation(handle,1,0);
        }
        var psi=new ProcessStartInfo(Executable) {
            CreateNoWindow=true,UseShellExecute=false,RedirectStandardInput=true,
            RedirectStandardOutput=true,RedirectStandardError=true
        };
        if (Path.GetFileNameWithoutExtension(Executable).Equals("dotnet",StringComparison.OrdinalIgnoreCase))
            psi.ArgumentList.Add(Path.Combine(AppContext.BaseDirectory,"slidehand-ai.dll"));
        psi.ArgumentList.Add("model-host");
        return Process.Start(psi) ?? throw new IOException("model_host_failed");
    }
    static async Task<Reply> Send(Request req,bool launch,CancellationToken ct) {
        using var limit=CancellationTokenSource.CreateLinkedTokenSource(ct);
        limit.CancelAfter(TimeSpan.FromSeconds(185));
        using var pipe=new NamedPipeClientStream(".",PipeName,PipeDirection.InOut,PipeOptions.Asynchronous|PipeOptions.CurrentUserOnly);
        try {
            await pipe.ConnectAsync(60,limit.Token);
        } catch(TimeoutException) {
            if(!WaitNamedPipeW(@"\\.\pipe\"+PipeName,1) && Marshal.GetLastWin32Error()==2) {
                if(!launch) return new(false);
                using var child=StartHost();
                await pipe.ConnectAsync(8000,limit.Token);
            } else {
                try { await pipe.ConnectAsync(launch?180000:1200,limit.Token); }
                catch(TimeoutException) {throw new IOException("model_busy");}
            }
        }
        CheckPeer(pipe,false);
        await Write(pipe,req,limit.Token);
        var response=await Read<Reply>(pipe,limit.Token);
        await pipe.WriteAsync(new byte[]{1},limit.Token);
        if(response.Error!=null) throw new InvalidDataException(response.Error);
        return response;
    }
    public static Task<Reply> Control(string op,CancellationToken ct)=>Send(new(op,""),false,ct);
    public Task<Reply> Prepare(CancellationToken ct)=>Send(new("prepare",fingerprint),true,ct);
    public async Task<int> Choose(string prompt,int count,Frame? frame,CancellationToken ct,bool canImage) {
        Last=new(false);
        Last=await Send(new("infer",fingerprint,prompt,count,frame,canImage),true,ct);
        return Last.Choice ?? throw new InvalidDataException("invalid_decision");
    }

    // The host owns one backend. It never owns actions, window state or client permissions.
    sealed class RuntimeSession : IDisposable {
        readonly Children job=new();
        Backend? model;
        EventWaitHandle? reservation;
        static EventWaitHandle Reserve(Config cfg) {
            using var user=WindowsIdentity.GetCurrent();
            var id=Digest($"{user.User?.Value}|{cfg.Model.ToUpperInvariant()}");
            var lease=new EventWaitHandle(false,EventResetMode.ManualReset,
                @"Local\slidehand-ai-weight-"+id,out bool created);
            if(created) return lease;
            lease.Dispose();
            throw new IOException("model_in_use_elsewhere");
        }
        string? key;
        long last=Stopwatch.GetTimestamp();
        public TimeSpan Remaining=>TimeSpan.FromSeconds(model==null?10:IdleSeconds)-Stopwatch.GetElapsedTime(last);

        void Unload() {
            var active=model;
            model=null;
            key=null;
            try { active?.Dispose(); }
            finally { reservation?.Dispose(); reservation=null; }
        }
        public void Dispose() {
            try { Unload(); } finally { job.Dispose(); }
        }

        public async Task<Reply> Handle(Request req,CancellationToken ct) {
            if(req.Op is "status" or "unload") {
                if(req.Op=="unload" || model is {Alive:false}) Unload();
                return new(model!=null,model?.Pid,IdleSecondsLeft:model==null?0:(int)Math.Ceiling(Remaining.TotalSeconds));
            }
            if(req.Op is not ("prepare" or "infer") || req.Op=="infer" &&
                (req.Prompt is not {Length:>0 and <=65536} || req.Count is <1 or >16))
                throw new InvalidDataException("invalid_inference_request");
            if(req.Image!=null)
                req.Image.Validate(req.Image.ObservationId);
            bool reused=model!=null && key==req.Key && model.Alive;
            long readyMs=0,warmupMs=0;
            if(!reused) {
                var cfg=Config.Load("config.json");
                if (Fingerprint(cfg)!=req.Key) throw new InvalidDataException("model_config_changed");
                Unload();
                var watch=Stopwatch.StartNew();
                try {
                    reservation=Reserve(cfg);
                    model=new Backend(job,cfg);
                    await model.Ready(ct);
                    readyMs=watch.ElapsedMilliseconds;
                    watch.Restart();
                    await Wire.WarmUp(model,ct);
                    warmupMs=watch.ElapsedMilliseconds;
                } catch {Unload();throw;}
                key=req.Key;
                last=Stopwatch.GetTimestamp();
            }
            if(req.Op=="prepare") last=Stopwatch.GetTimestamp();
            int? choice=null;
            if(req.Op=="infer") {
                using var run=CancellationTokenSource.CreateLinkedTokenSource(ct);
                run.CancelAfter(180000);
                try {choice=await model!.Choose(req.Prompt!,req.Count,req.Image,run.Token,req.CanImage);}
                finally {last=Stopwatch.GetTimestamp();}
            }
            return new(true,model!.Pid,readyMs,warmupMs,reused,(int)Math.Ceiling(Remaining.TotalSeconds),
                choice,model.CompletionTokens,model.PromptMs,model.GenerationMs,model.Reviewed);
        }
    }

    public static async Task<int> Host(CancellationToken ct) {
        Console.SetOut(TextWriter.Null);
        Console.SetError(TextWriter.Null);
        NamedPipeServerStream pipe;
        try {
            pipe=new(PipeName,PipeDirection.InOut,1,PipeTransmissionMode.Byte,PipeOptions.Asynchronous|PipeOptions.CurrentUserOnly);
        } catch(IOException) {return 0;} // Another starter already owns the single server.
        using var listener=pipe;
        using var session=new RuntimeSession();
        while(!ct.IsCancellationRequested && session.Remaining>TimeSpan.Zero) {
            using var idle=CancellationTokenSource.CreateLinkedTokenSource(ct);
            idle.CancelAfter(TimeSpan.FromTicks(Math.Max(0,session.Remaining.Ticks)));
            bool accepted=false;
            try {
                await pipe.WaitForConnectionAsync(idle.Token);
                accepted=true;
                CheckPeer(pipe,true);
                using var read=CancellationTokenSource.CreateLinkedTokenSource(idle.Token);
                read.CancelAfter(5000);
                var req=await Read<Request>(pipe,read.Token);
                if(session.Remaining<=TimeSpan.Zero) break;
                Reply result;
                try {result=await session.Handle(req,ct);}
                catch(Exception e) {result=new(false,Error:e.Message);}
                using var drain=CancellationTokenSource.CreateLinkedTokenSource(ct);
                drain.CancelAfter(2000);
                await Write(pipe,result,drain.Token);
                // Disconnect only after the client consumed the response.
                await pipe.ReadExactlyAsync(new byte[1],drain.Token);
                if(req.Op=="unload") return 0;
            } catch (Exception e) when (e is IOException or OperationCanceledException or JsonException or
                InvalidDataException or ArgumentException or InvalidOperationException or System.ComponentModel.Win32Exception) {
                if(idle.IsCancellationRequested) break;
            } finally {if(accepted) pipe.Disconnect();}
        }
        return 0;
    }
}
