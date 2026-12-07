using System.Runtime.InteropServices;
using NAudio.CoreAudioApi;

namespace AirPodsMaxEQ;

/// <summary>
/// Windows device plumbing: find the virtual cable, make it the default output,
/// and rename it so it shows up in Windows as "AirPods Max EQ".
/// </summary>
public static class Routing
{
    public const string EqDeviceName = "AirPods Max EQ";

    static readonly string[] VirtualHints = { "VB-Audio", "CABLE", "Virtual", "VoiceMeeter" };

    public static bool IsVirtual(MMDevice d) =>
        VirtualHints.Any(h => d.FriendlyName.Contains(h, StringComparison.OrdinalIgnoreCase)
                           || SafeIfaceName(d).Contains(h, StringComparison.OrdinalIgnoreCase));

    /// <summary>The adapter name, e.g. "VB-Audio Virtual Cable". It stays the same after a rename.</summary>
    public static string SafeIfaceName(MMDevice d)
    {
        try { return d.DeviceFriendlyName ?? ""; } catch { return ""; }
    }

    /// <summary>The playback side of the cable whose recording side is <paramref name="captureId"/>.</summary>
    public static MMDevice? CablePlaybackFor(string captureId)
    {
        using var en = new MMDeviceEnumerator();
        var cap = en.GetDevice(captureId);
        string iface = SafeIfaceName(cap);
        var renders = en.EnumerateAudioEndPoints(DataFlow.Render, DeviceState.Active).ToList();
        return renders.FirstOrDefault(r => iface != "" && SafeIfaceName(r) == iface)
            ?? renders.FirstOrDefault(r => r.FriendlyName.Contains("CABLE Input", StringComparison.OrdinalIgnoreCase));
    }

    public static string? DefaultOutputId()
    {
        try
        {
            using var en = new MMDeviceEnumerator();
            return en.GetDefaultAudioEndpoint(DataFlow.Render, Role.Multimedia).ID;
        }
        catch { return null; }
    }

    public static bool IsActive(string id)
    {
        try
        {
            using var en = new MMDeviceEnumerator();
            return en.GetDevice(id).State == DeviceState.Active;
        }
        catch { return false; }
    }

    /// <summary>Make a device the default for all three roles (console, multimedia, communications).</summary>
    public static void SetDefaultOutput(string id)
    {
        var pc = (IPolicyConfig)new PolicyConfigClient();
        try
        {
            for (int role = 0; role < 3; role++)
                Marshal.ThrowExceptionForHR(pc.SetDefaultEndpoint(id, role));
        }
        finally { Marshal.ReleaseComObject(pc); }
    }

    /// <summary>The same rename as Sound settings → device → Properties → name field.</summary>
    public static void Rename(string id, string name)
    {
        var pc = (IPolicyConfig)new PolicyConfigClient();
        var key = new PropertyKeyStruct { fmtid = new Guid("a45c254e-df1c-4efd-8020-67d146a850e0"), pid = 2 }; // PKEY_Device_DeviceDesc
        var pv = new PropVariant { vt = 31 /*VT_LPWSTR*/, p = Marshal.StringToCoTaskMemUni(name) };
        try { Marshal.ThrowExceptionForHR(pc.SetPropertyValue(id, 0, ref key, ref pv)); }
        finally
        {
            Marshal.FreeCoTaskMem(pv.p);
            Marshal.ReleaseComObject(pc);
        }
    }

    // ---- undocumented but long-stable IPolicyConfig (used by the Sound control panel) ----

    [ComImport, Guid("870af99c-171d-4f9e-af0d-e63df40c2bc9")]
    class PolicyConfigClient { }

    [StructLayout(LayoutKind.Sequential)]
    struct PropertyKeyStruct { public Guid fmtid; public int pid; }

    [StructLayout(LayoutKind.Explicit, Size = 24)]
    struct PropVariant
    {
        [FieldOffset(0)] public ushort vt;
        [FieldOffset(8)] public IntPtr p;
    }

    [ComImport, Guid("f8679f50-850a-41cf-9c72-430f290290c8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IPolicyConfig
    {
        // vtable placeholders, never called
        [PreserveSig] int GetMixFormat();
        [PreserveSig] int GetDeviceFormat();
        [PreserveSig] int ResetDeviceFormat();
        [PreserveSig] int SetDeviceFormat();
        [PreserveSig] int GetProcessingPeriod();
        [PreserveSig] int SetProcessingPeriod();
        [PreserveSig] int GetShareMode();
        [PreserveSig] int SetShareMode();
        [PreserveSig] int GetPropertyValue();
        [PreserveSig] int SetPropertyValue([MarshalAs(UnmanagedType.LPWStr)] string deviceId, int fxStore,
                                           ref PropertyKeyStruct key, ref PropVariant value);
        [PreserveSig] int SetDefaultEndpoint([MarshalAs(UnmanagedType.LPWStr)] string deviceId, int role);
        [PreserveSig] int SetEndpointVisibility();
    }
}
