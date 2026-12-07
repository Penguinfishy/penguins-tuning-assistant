using NAudio.CoreAudioApi;
using NAudio.Wave;
using NAudio.Wave.SampleProviders;

namespace AirPodsMaxEQ;

/// <summary>
/// Captures from the virtual cable (e.g. "CABLE Output"), runs the correction EQ,
/// and plays the result on the AirPods Max.
/// </summary>
public sealed class AudioEngine : IDisposable
{
    WasapiCapture? capture;
    WasapiOut? output;
    BufferedWaveProvider? buffer;
    EqSampleProvider? eq;

    public bool Running => output != null;
    public event Action<string>? Stopped;

    bool eqEnabled = true;
    double intensity = 1.0;

    public bool EqEnabled
    {
        get => eqEnabled;
        set { eqEnabled = value; if (eq != null) eq.Enabled = value; }
    }

    public double Intensity
    {
        get => intensity;
        set { intensity = value; eq?.SetIntensity(value); }
    }

    public string FormatInfo { get; private set; } = "";

    public static List<MMDevice> List(DataFlow flow)
    {
        using var en = new MMDeviceEnumerator();
        return en.EnumerateAudioEndPoints(flow, DeviceState.Active).ToList();
    }

    public void Start(string inputId, string outputId)
    {
        Stop();
        using var en = new MMDeviceEnumerator();
        var inDev = en.GetDevice(inputId);
        var outDev = en.GetDevice(outputId);

        try
        {
            capture = new WasapiCapture(inDev, true, 10);
            var cf = capture.WaveFormat;
            if (cf.BitsPerSample != 32)
                throw new InvalidOperationException($"Unexpected input format {cf} (need 32-bit float).");

            // same bytes as the device's float mix format, described as plain IEEE float
            var floatFmt = WaveFormat.CreateIeeeFloatWaveFormat(cf.SampleRate, cf.Channels);
            buffer = new BufferedWaveProvider(floatFmt)
            {
                BufferDuration = TimeSpan.FromSeconds(1),
                DiscardOnBufferOverflow = true,
                ReadFully = true, // silence on underrun instead of stopping
            };
            capture.DataAvailable += (_, e) => buffer?.AddSamples(e.Buffer, 0, e.BytesRecorded);
            capture.RecordingStopped += (_, e) => { if (e.Exception != null) Fail("Input stopped: " + e.Exception.Message); };

            eq = new EqSampleProvider(buffer, floatFmt.SampleRate) { Enabled = eqEnabled };
            eq.SetIntensity(intensity);

            ISampleProvider chain = eq;
            int outRate = outDev.AudioClient.MixFormat.SampleRate;
            int outCh = outDev.AudioClient.MixFormat.Channels;
            if (chain.WaveFormat.Channels == 1 && outCh >= 2) chain = new MonoToStereoSampleProvider(chain);
            else if (chain.WaveFormat.Channels > 2) throw new InvalidOperationException(
                $"Set the virtual cable to 2 channels (it's {chain.WaveFormat.Channels}).");
            if (outRate != chain.WaveFormat.SampleRate) chain = new WdlResamplingSampleProvider(chain, outRate);

            output = new WasapiOut(outDev, AudioClientShareMode.Shared, true, 40);
            output.PlaybackStopped += (_, e) => { if (e.Exception != null) Fail("Output stopped: " + e.Exception.Message); };
            output.Init(chain);

            FormatInfo = $"{cf.SampleRate / 1000.0:0.#} kHz in → {outRate / 1000.0:0.#} kHz out";
            capture.StartRecording();
            output.Play();
        }
        catch
        {
            Stop();
            throw;
        }
    }

    void Fail(string msg)
    {
        Stop();
        Stopped?.Invoke(msg);
    }

    public void Stop()
    {
        var c = capture; var o = output;
        capture = null; output = null; buffer = null; eq = null;
        try { c?.StopRecording(); } catch { }
        try { o?.Stop(); } catch { }
        c?.Dispose();
        o?.Dispose();
    }

    public void Dispose() => Stop();
}

/// <summary>Reads float audio from the buffer, keeps latency bounded, applies the EQ.</summary>
sealed class EqSampleProvider : ISampleProvider
{
    readonly BufferedWaveProvider source;
    readonly ISampleProvider samples;
    readonly int channels;
    readonly double sampleRate;
    volatile EqDesign design;
    double[,] z1, z2; // filter state [filter, channel]
    byte[] discard = new byte[0];

    public volatile bool Enabled = true;
    public WaveFormat WaveFormat => samples.WaveFormat;

    public EqSampleProvider(BufferedWaveProvider source, int sampleRate)
    {
        this.source = source;
        samples = source.ToSampleProvider();
        channels = source.WaveFormat.Channels;
        this.sampleRate = sampleRate;
        design = new EqDesign(sampleRate, 1.0);
        z1 = new double[design.Filters.Length, channels];
        z2 = new double[design.Filters.Length, channels];
    }

    public void SetIntensity(double intensity) => design = new EqDesign(sampleRate, intensity);

    public int Read(float[] buf, int offset, int count)
    {
        // The cable and the Bluetooth headphones run on different clocks; if the
        // backlog grows, drop the excess so latency stays low (~60 ms).
        var fmt = source.WaveFormat;
        if (source.BufferedDuration > TimeSpan.FromMilliseconds(200))
        {
            int keep = fmt.AverageBytesPerSecond * 60 / 1000 / fmt.BlockAlign * fmt.BlockAlign;
            int drop = source.BufferedBytes - keep;
            if (discard.Length < drop) discard = new byte[drop];
            source.Read(discard, 0, drop);
        }

        int n = samples.Read(buf, offset, count);
        var d = design;
        if (!Enabled)
        {
            // level-matched bypass: same loudness, no EQ
            float g = d.BypassGain;
            for (int i = 0; i < n; i++) buf[offset + i] *= g;
            return n;
        }

        var f = d.Filters;
        float pre = d.Preamp;
        for (int i = 0; i < n; i++)
        {
            int ch = i % channels;
            double x = buf[offset + i] * pre;
            for (int k = 0; k < f.Length; k++)
            {
                var q = f[k];
                double y = q.B0 * x + z1[k, ch];
                z1[k, ch] = q.B1 * x - q.A1 * y + z2[k, ch];
                z2[k, ch] = q.B2 * x - q.A2 * y;
                x = y;
            }
            buf[offset + i] = (float)Math.Clamp(x, -1.0, 1.0);
        }
        return n;
    }
}
