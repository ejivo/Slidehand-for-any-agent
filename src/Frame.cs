using System.Buffers.Binary;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Text.Json;

sealed record ImageRegion(int Index,int X,int Y,int Width,int Height);
sealed record Frame(string ObservationId,string Mime,string Data,ImageRegion[]? Regions=null)
{
    const int MaxBytes = 1024 * 1024;
    public const int MaxEncoded = (MaxBytes + 2) / 3 * 4;
    // Tiny blue/red test swatches, independent of any desktop content.
    public static Frame Sample() => new("warmup","image/png",
        "iVBORw0KGgoAAAANSUhEUgAAAIAAAABACAYAAADS1n9/AAAAAXNSR0IArs4c6QAAAARnQU1BAACxjwv8YQUAAAAJcEhZcwAAFiUAABYlAUlSJPAAAAHlSURBVHhe7ZIhjkVBDMPe/S+9yy0ZBPp3LJk0SlC/v8dpPh4et3gPcJz3AMd5D3Cc9wDH0Qf4vt9yhgN1BU3YrzvDgbqCJuzXneFAXUET9uvOcKCuoAn7dWc4UFfQhP26MxyoK2jCft0ZDtQVNGG/7gwH6gqasF93hgN1BU3YrzvDgbqCJuzXneFAXUET9uvOcKCuoAn7dWc4UFfQhP26MxyoK2jCft0ZDtQVNGG/7gwH6gqasF93hgN1BU3YrzvDgbqCJuzXneFAXUET9uvOcKCuoAn7dWc4UFfQhP26MxyoK2jCft0ZDtQVNGG/7gwH6gqasF93hgN1BU3YrzvDgbqCJuzXneFAXUET9uvOcKCuoAn7dWc4UFfQhP26MxyoK2jCft0ZDtQVNGG/7gwH6gqasF93hgN1BU3YrzvDgbqCJuzXneFAXUET9uvOcKCuoAn7dWc4UFfQhP26MxyoK2jCft0ZDtQVNGG/7gwH6gqasF93hgN1BU3YrzvDgbqCJuzXneFAXUET9uvOcKCuoAn7dWc4UFfQhP26MxyoK2jCft0ZDtQVNGG/7gwH6gqasF93hgN1BU3YrzvDgbqCJuzXneFAXUET9uvOcKCu4MnjBO8BjvMe4DjvAY7zHuA47wGO8w+9h288HPhm2wAAAABJRU5ErkJggg==");

    public static Frame Read(JsonElement input,string observationId)
    {
        return (input.Deserialize<Frame>(Wire.Json) ?? throw new InvalidDataException("invalid_image")).Validate(observationId);
    }

    // A record copy can replace Data. Keep cached bytes outside the record.
    static readonly System.Runtime.CompilerServices.ConditionalWeakTable<Frame,byte[]> Decoded=new();
    internal byte[] Bytes() => Decoded.GetValue(this,static frame=>Convert.FromBase64String(frame.Data));

    internal Frame Validate(string observationId)
    {
        var frame=this;
        if (string.IsNullOrWhiteSpace(observationId) || frame.ObservationId!=observationId)
            throw new InvalidDataException("stale_image");
        if (frame.Data is not {Length: >0 and <= MaxEncoded} || frame.Mime is not ("image/jpeg" or "image/png"))
            throw new InvalidDataException("invalid_image");
        byte[] bytes;
        try { bytes=Bytes(); }
        catch(FormatException) { throw new InvalidDataException("invalid_image"); }
        if (bytes.Length>MaxBytes || bytes.Length<32 || Convert.ToBase64String(bytes)!=frame.Data)
            throw new InvalidDataException("invalid_image");
        var (w,h)=Dimensions(bytes,frame.Mime);
        if (w is <1 or >1280 || h is <1 or >1280) throw new InvalidDataException("invalid_image_dimensions");
        if (frame.Regions is { } regions) {
            if (regions.Length>40 || regions.Any(r=>r==null || r.Index is <0 or >=40 ||
                r.Width<1 || r.Height<1 || r.X<0 || r.Y<0 || r.X>w-r.Width || r.Y>h-r.Height) ||
                regions.DistinctBy(r=>r.Index).Count()!=regions.Length ||
                regions.DistinctBy(r=>(r.X,r.Y,r.Width,r.Height)).Count()!=regions.Length)
                throw new InvalidDataException("invalid_image_regions");
        }
        return frame;
    }

    public (int Width,int Height) Size() => Dimensions(Bytes(),Mime);

    // Build a model-only view. Authorization, pixel verification and dispatch keep the original frame and indices.
    internal Frame ButtonView()
    {
        if (Regions is not {Length:>0} boxes) throw new InvalidDataException("missing_region");
        using var stream=new MemoryStream(Bytes(),writable:false);
        using var input=new Bitmap(stream);
        int left=Math.Max(0,boxes.Min(b=>b.X)-4),top=Math.Max(0,boxes.Min(b=>b.Y)-4);
        int width=Math.Min(input.Width,boxes.Max(b=>b.X+b.Width)+4)-left;
        int height=Math.Min(input.Height,boxes.Max(b=>b.Y+b.Height)+4)-top;
        double ratio=Math.Min(1,512d/Math.Max(width,height));
        int w=Math.Max(1,(int)Math.Round(width*ratio)),h=Math.Max(1,(int)Math.Round(height*ratio));
        var scaled=boxes.Select(b=>new ImageRegion(b.Index,(b.X-left)*w/width,(b.Y-top)*h/height,
            b.Width*w/width,b.Height*h/height)).ToArray();
        if (scaled.Any(b=>b.Width<16 || b.Height<16)) return this;
        using var output=new Bitmap(w,h);
        using (var graphics=Graphics.FromImage(output)) {
            graphics.InterpolationMode=InterpolationMode.HighQualityBilinear;
            graphics.DrawImage(input,new Rectangle(0,0,w,h),left,top,width,height,GraphicsUnit.Pixel);
        }
        using var bytes=new MemoryStream();
        output.Save(bytes,ImageFormat.Jpeg);
        return new(ObservationId,"image/jpeg",Convert.ToBase64String(bytes.GetBuffer(),0,(int)bytes.Length),scaled);
    }

    // Bound the decoded dimensions before handing the original bytes to the runtime.
    static (int,int) Dimensions(ReadOnlySpan<byte> b,string mime)
    {
        if (mime=="image/png") {
            if (!b.StartsWith(new byte[]{137,80,78,71,13,10,26,10,0,0,0,13,73,72,68,82}) ||
                !b.EndsWith(new byte[]{0,0,0,0,73,69,78,68,174,66,96,130}))
                throw new InvalidDataException("invalid_image");
            return (BinaryPrimitives.ReadInt32BigEndian(b[16..]),BinaryPrimitives.ReadInt32BigEndian(b[20..]));
        }
        if (b[0]!=255 || b[1]!=216 || b[^2]!=255 || b[^1]!=217) throw new InvalidDataException("invalid_image");
        for (int i=2; i+9<=b.Length;) {
            if (b[i++]!=255) break;
            while (i<b.Length && b[i]==255) i++;
            if (i+8>b.Length) break;
            int marker=b[i++];
            int size=BinaryPrimitives.ReadUInt16BigEndian(b[i..]);
            if (size<2 || i+size>b.Length || marker==0xda) break;
            if (marker is 0xc0 or 0xc1 or 0xc2 && size>=8)
                return (BinaryPrimitives.ReadUInt16BigEndian(b[(i+5)..]),BinaryPrimitives.ReadUInt16BigEndian(b[(i+3)..]));
            i+=size;
        }
        throw new InvalidDataException("invalid_image");
    }

    public static object Content(string prompt,Frame? image) => image is null ? prompt : new object[] {
        new {type="image_url",image_url=new {url=$"data:{image.Mime};base64,{image.Data}"}},
        new {type="text",text=prompt}
    };
}
