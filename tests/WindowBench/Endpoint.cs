using System;
using System.Linq;
using System.Net;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Forms.Integration;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Http;
using Microsoft.Extensions.Logging;

namespace WindowBench;

partial class Bench
{
    WebApplication? endpoint;
    internal string? Address { get; private set; }

    async Task StartEndpoint()
    {
        foreach (int port in new[]{19735, 0})
        {
            var builder = WebApplication.CreateSlimBuilder();
            builder.Configuration.Sources.Clear();
            builder.Logging.ClearProviders();
            builder.WebHost.ConfigureKestrel(k => k.Listen(IPAddress.Loopback, port));
            var server = builder.Build();
            server.MapGet("/state", async (HttpContext ctx) =>
            {
                if (ctx.Request.Host.Host != "127.0.0.1" || ctx.Request.Headers.ContainsKey("Origin"))
                    return Results.StatusCode(403);
                ctx.Response.Headers.CacheControl = "no-store";
                var value = await Dispatcher.InvokeAsync(ReadScene,
                    System.Windows.Threading.DispatcherPriority.Background, ctx.RequestAborted);
                return Results.Json(value);
            });
            try
            {
                await server.StartAsync();
                if (!IsLoaded) { await server.DisposeAsync(); return; }
                endpoint = server;
                Address = server.Urls.Single() + "/state";
                Access.Text += "   API " + new Uri(Address).Port;
                Access.ToolTip = Address;
                return;
            }
            catch (System.IO.IOException)
            {
                await server.DisposeAsync();
            }
        }
        Access.Text += "   API 未启动";
    }

    object ReadScene()
    {
        UpdateLayout();
        if (challenge!=null) return ReadColorState(challenge);
        var content = Viewport.Template.FindName("PART_ScrollContentPresenter", Viewport) as FrameworkElement ?? Viewport;
        var viewport = new Rect(content.PointToScreen(new Point()),
            content.PointToScreen(new Point(content.ActualWidth, content.ActualHeight)));
        var controls = items.Select((item, index) =>
        {
            var panel = (DockPanel)((Border)Board.Children[index]).Child;
            var target = (FrameworkElement)panel.Children[1];
            var rect = new Rect(target.PointToScreen(new Point()),
                target.PointToScreen(new Point(target.ActualWidth, target.ActualHeight)));
            var clipped = Rect.Intersect(rect, viewport);
            bool visible = target.IsVisible && WindowState != WindowState.Minimized
                && clipped.Width > 0 && clipped.Height > 0;
            string? text = target switch {
                TextBox box => box.Text,
                ComboBox list => list.Text,
                ContentControl button => button.Content?.ToString(),
                WindowsFormsHost { Child: System.Windows.Forms.TrackBar } => null,
                WindowsFormsHost host => host.Child?.Text,
                Painted => item.Text,
                _ => null
            };
            return new { item.Id, engine = Scene.Engines[item.Engine],
                kind = target is WindowsFormsHost native ? native.Child?.GetType().Name : target.GetType().Name,
                label = item.Text, text, visible, fullyVisible = visible && viewport.Contains(rect),
                rect = new[]{rect.X, rect.Y, rect.Width, rect.Height} };
        }).ToArray();
        return new { pid = Environment.ProcessId, seed, round = round+1, hits, controls };
    }
}
