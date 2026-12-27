using System;
using System.IO;
using System.Text;
using System.Diagnostics;
using System.Web.Script.Serialization;

internal static class BatchInput
{
    // Fields are populated by JavaScriptSerializer.
#pragma warning disable 0649
    public sealed class Plan
    {
        public string action, directory, observation_file, observation_id, session_id;
        public long window, expires;
        public int x, y, dx, dy, count, overlay_pid, owner, pid;
        public uint down, up;
        public int[] rect;
    }

#pragma warning restore 0649
    static int Main()
    {
        try {
            var json = new JavaScriptSerializer();
            var line = new StreamReader(Console.OpenStandardInput(), Encoding.UTF8).ReadLine();
            var p = json.Deserialize<Plan>(line);
            var file = Path.Combine(p.directory, "session.json");
            var sessionStamp = File.GetLastWriteTimeUtc(file);
            var obsStamp = File.GetLastWriteTimeUtc(p.observation_file);
            var session = json.Deserialize<Plan>(File.ReadAllText(file));
            var obs = json.DeserializeObject(File.ReadAllText(p.observation_file)) as System.Collections.Generic.Dictionary<string,object>;
            using (var owner = Process.GetProcessById(p.owner)) {
                if (owner.HasExited || session.session_id != p.session_id || session.pid != p.overlay_pid ||
                    (string)obs["observation_id"] != p.observation_id || DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() > p.expires)
                    throw new InvalidOperationException("stale_observation");
                AcuDesktopInput.Perform(p.action,p.window,(uint)p.pid,p.rect,p.x,p.y,p.dx,p.dy,p.down,p.up,p.count,
                    p.directory,p.overlay_pid,p.observation_file,obsStamp,sessionStamp,true);
            }
            Console.WriteLine("ok");
            return 0;
        } catch(Exception e) {
            Console.WriteLine(e is InvalidOperationException ? e.Message : e.GetType().Name);
            return 1;
        }
    }
}
