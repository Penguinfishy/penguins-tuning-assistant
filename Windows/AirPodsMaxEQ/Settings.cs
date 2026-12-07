using System.Text.Json;

namespace AirPodsMaxEQ;

public sealed class Settings
{
    public string? InputId { get; set; }
    public string? OutputId { get; set; }
    public bool EqOn { get; set; } = true;
    public int Intensity { get; set; } = 100;
    public bool AutoStart { get; set; } = true;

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
