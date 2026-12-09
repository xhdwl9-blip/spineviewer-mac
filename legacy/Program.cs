#nullable enable
using System.Text;
using System.Text.Json;

namespace Legacy;

interface IPreview
{
    void Describe(Utf8JsonWriter output);
    void Frame(Utf8JsonWriter output, string animation, string skin, float time, bool bones);
}

static class Program
{
    static void Send(Action<Utf8JsonWriter> encode)
    {
        using var buffer = new MemoryStream();
        using (var output = new Utf8JsonWriter(buffer))
            encode(output);
        Console.WriteLine(Encoding.UTF8.GetString(buffer.GetBuffer(), 0, (int)buffer.Length));
    }

    static void Main()
    {
        IPreview? preview = null;
        string? line;
        while ((line = Console.ReadLine()) != null)
        {
            try
            {
                using var message = JsonDocument.Parse(line);
                var request = message.RootElement;
                if (request.TryGetProperty("version", out var version))
                {
                    var model = request.GetProperty("model").GetString()!;
                    var atlas = request.GetProperty("atlas").GetString()!;
                    var isJson = request.GetProperty("isJson").GetBoolean();
                    var dimensions = request.GetProperty("dimensions");
                    preview = version.GetString() switch
                    {
                        "3.0" or "3.1" or "3.2" or "3.3" or "3.4" => new Runtime34(model, atlas, isJson, dimensions),
                        "3.5" => new Runtime35(model, atlas, isJson, dimensions),
                        "3.6" => new Runtime36(model, atlas, isJson, dimensions),
                        "3.7" => new Runtime37(model, atlas, isJson, dimensions),
                        "3.8" => new Runtime38(model, atlas, isJson, dimensions),
                        _ => throw new InvalidDataException("This legacy Spine version is unavailable.")
                    };
                    Send(preview.Describe);
                }
                else
                {
                    var animation = request.GetProperty("animation").GetString()!;
                    var skin = request.GetProperty("skin").GetString()!;
                    var time = request.GetProperty("time").GetSingle();
                    var bones = request.GetProperty("bones").GetBoolean();
                    Send(output => preview!.Frame(output, animation, skin, time, bones));
                }
            }
            catch (Exception error)
            {
                Send(output =>
                {
                    output.WriteStartObject();
                    output.WriteString("error", error.Message);
                    output.WriteEndObject();
                });
            }
        }
    }
}
