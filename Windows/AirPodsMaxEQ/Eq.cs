namespace AirPodsMaxEQ;

public enum FilterType { Peak, LowShelf, HighShelf }

public record Band(FilterType Type, double Freq, double GainDb, double Q);

/// <summary>
/// Correction for the AirPods Max, fitted to the frequency-response graph
/// (target: flat at the ~85 dB midrange level). The fit lands within about
/// ±1 dB from 25 Hz to 20 kHz. The exception is the narrow notch near
/// 5.3 kHz, which is only partly filled on purpose: it moves with fit and
/// seal, and filling it fully makes the sound harsh.
/// </summary>
public static class AirPodsMaxProfile
{
    public static readonly Band[] Bands =
    {
        new(FilterType.Peak,       40,  -6.4, 1.22),  // tame the 30–60 Hz bass hump
        new(FilterType.Peak,      376,  +1.6, 3.40),  // small lower-mid dip
        new(FilterType.Peak,     1840,  +5.2, 2.25),  // 1.5–2.3 kHz presence dip
        new(FilterType.Peak,     4120,  +6.0, 2.30),  // 4 kHz dip
        new(FilterType.Peak,     4490,  -7.8, 5.00),  // sharp 4.5 kHz spike
        new(FilterType.Peak,     5820,  +6.0, 1.53),  // 5–7 kHz suckout (partially)
        new(FilterType.Peak,     8120,  -7.4, 4.88),  // 8 kHz peak
        new(FilterType.Peak,    11760,  -4.9, 4.99),  // 12 kHz peak
        new(FilterType.HighShelf,13940, -3.8, 1.00),  // overall treble lift above 13 kHz
    };

    /// <summary>Headroom so the boosts can't clip.</summary>
    public const double PreampDb = -6.5;
}

/// <summary>RBJ-cookbook biquad, transposed direct form II, per channel.</summary>
public sealed class Biquad
{
    public double B0, B1, B2, A1, A2;

    public static Biquad Design(Band band, double sampleRate, double gainScale)
    {
        double g = band.GainDb * gainScale;
        double A = Math.Pow(10, g / 40);
        double w0 = 2 * Math.PI * band.Freq / sampleRate;
        double cos = Math.Cos(w0), alpha = Math.Sin(w0) / (2 * band.Q);
        double b0, b1, b2, a0, a1, a2;
        switch (band.Type)
        {
            case FilterType.Peak:
                b0 = 1 + alpha * A; b1 = -2 * cos; b2 = 1 - alpha * A;
                a0 = 1 + alpha / A; a1 = -2 * cos; a2 = 1 - alpha / A;
                break;
            case FilterType.LowShelf:
            {
                double s = 2 * Math.Sqrt(A) * alpha;
                b0 = A * ((A + 1) - (A - 1) * cos + s);
                b1 = 2 * A * ((A - 1) - (A + 1) * cos);
                b2 = A * ((A + 1) - (A - 1) * cos - s);
                a0 = (A + 1) + (A - 1) * cos + s;
                a1 = -2 * ((A - 1) + (A + 1) * cos);
                a2 = (A + 1) + (A - 1) * cos - s;
                break;
            }
            default: // HighShelf
            {
                double s = 2 * Math.Sqrt(A) * alpha;
                b0 = A * ((A + 1) + (A - 1) * cos + s);
                b1 = -2 * A * ((A - 1) + (A + 1) * cos);
                b2 = A * ((A + 1) + (A - 1) * cos - s);
                a0 = (A + 1) - (A - 1) * cos + s;
                a1 = 2 * ((A - 1) - (A + 1) * cos);
                a2 = (A + 1) - (A - 1) * cos - s;
                break;
            }
        }
        return new Biquad { B0 = b0 / a0, B1 = b1 / a0, B2 = b2 / a0, A1 = a1 / a0, A2 = a2 / a0 };
    }
}

/// <summary>A full filter chain for one sample rate / intensity, immutable once built.</summary>
public sealed class EqDesign
{
    public readonly Biquad[] Filters;
    public readonly float Preamp;
    /// <summary>
    /// Gain used while bypassed, so EQ off is about as loud as EQ on (fair A/B).
    /// It's the average level change the EQ makes across 100 Hz–10 kHz.
    /// </summary>
    public readonly float BypassGain;

    public EqDesign(double sampleRate, double intensity)
    {
        Filters = AirPodsMaxProfile.Bands
            .Where(b => b.Freq < sampleRate * 0.45)
            .Select(b => Biquad.Design(b, sampleRate, intensity))
            .ToArray();
        Preamp = (float)Math.Pow(10, AirPodsMaxProfile.PreampDb * intensity / 20);

        double sum = 0; const int n = 200;
        for (int i = 0; i < n; i++) sum += ResponseDb(100 * Math.Pow(100, i / (n - 1.0)), sampleRate);
        BypassGain = (float)Math.Pow(10, sum / n / 20);
    }

    /// <summary>Total response in dB (filters + preamp) at frequency f.</summary>
    public double ResponseDb(double f, double fs)
    {
        double w = 2 * Math.PI * f / fs, cr = Math.Cos(w), ci = -Math.Sin(w), c2r = Math.Cos(2 * w), c2i = -Math.Sin(2 * w);
        double db = 20 * Math.Log10(Preamp);
        foreach (var q in Filters)
        {
            double nr = q.B0 + q.B1 * cr + q.B2 * c2r, ni = q.B1 * ci + q.B2 * c2i;
            double dr = 1 + q.A1 * cr + q.A2 * c2r, di = q.A1 * ci + q.A2 * c2i;
            db += 10 * Math.Log10((nr * nr + ni * ni) / (dr * dr + di * di));
        }
        return db;
    }

    /// <summary>Equalizer APO config text, so the same curve can run system-wide without this app.</summary>
    public static string ToEqualizerApo()
    {
        var sb = new System.Text.StringBuilder();
        sb.AppendLine("# AirPods Max flattening curve (generated by AirPodsMaxEQ)");
        sb.AppendLine(FormattableString.Invariant($"Preamp: {AirPodsMaxProfile.PreampDb:0.0} dB"));
        int i = 1;
        foreach (var b in AirPodsMaxProfile.Bands)
        {
            string t = b.Type switch { FilterType.Peak => "PK", FilterType.LowShelf => "LSC", _ => "HSC" };
            sb.AppendLine(FormattableString.Invariant(
                $"Filter {i++}: ON {t} Fc {b.Freq:0} Hz Gain {b.GainDb:0.0} dB Q {b.Q:0.00}"));
        }
        return sb.ToString();
    }
}
