using System.Text.Json;

namespace AirPodsMaxEQ;

public sealed class Settings
{
    public string? InputId { get; set; }
    public string? OutputId { get; set; }
    public bool EqOn { get; set; } = true;
    public int Intensity { get; set; } = 100;
    public bool AutoStart { get; set; } = true;
    public bool AutoRoute { get; set; } = true;
    /// <summary>The Windows default output before we switched it to the cable; restored on stop/exit.</summary>
    public string? PreviousDefaultId { get; set; }

    static string PathName => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "AirPodsMaxEQ", "settings.json");

    public static Settings Load()
    {
        try { return JsonSerializer.Deserialize<Settings>(File.ReadAllText(PathName)) ?? new(); }
        catch { return new(); }
    }

    public void Save()
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(PathName)!);
            File.WriteAllText(PathName, JsonSerializer.Serialize(this, new JsonSerializerOptions { WriteIndented = true }));
        }
        catch { }
    }
}
