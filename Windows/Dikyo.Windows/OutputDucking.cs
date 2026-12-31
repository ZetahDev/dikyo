using System;
using NAudio.CoreAudioApi;

namespace Dikyo.Windows;

/// <summary>Owns a temporary reduction of the current multimedia output, not the microphone.</summary>
internal sealed class OutputDucking : IDisposable
{
    internal interface IOutput : IDisposable
    {
        float Volume { get; set; }
    }

    private sealed class Endpoint : IOutput
    {
        private readonly MMDevice device;
        public Endpoint()
        {
            using var enumerator = new MMDeviceEnumerator();
            device = enumerator.GetDefaultAudioEndpoint(DataFlow.Render, Role.Multimedia);
        }
        public float Volume
        {
            get => device.AudioEndpointVolume.MasterVolumeLevelScalar;
            set => device.AudioEndpointVolume.MasterVolumeLevelScalar = value;
        }
        public void Dispose() => device.Dispose();
    }

    private readonly Func<IOutput> open;
    private IOutput? output;
    private float original, lowered;

    public OutputDucking() : this(() => new Endpoint()) { }
    internal OutputDucking(Func<IOutput> open) => this.open = open;

    public void Begin(float fraction)
    {
        if (output is not null || !float.IsFinite(fraction) || fraction < 0 || fraction >= 1) return;
        IOutput? candidate = null;
        try
        {
            candidate = open();
            float initial = candidate.Volume;
            if (!float.IsFinite(initial) || initial <= 0 || initial > 1) return;
            original = initial;
            lowered = initial * fraction;
            candidate.Volume = lowered;
            output = candidate;
            candidate = null;
            // Drivers may quantize the requested volume.
            try { lowered = output.Volume; } catch (Exception) { }
        }
        catch (Exception)
        {
            // Missing or disconnected output: dictation still works.
        }
        finally { Release(candidate); }
    }

    public void End()
    {
        var saved = output;
        output = null;
        if (saved is null) return;
        try
        {
            // A manual adjustment must take precedence over our original level.
            if (Math.Abs(saved.Volume - lowered) < 0.0005f) saved.Volume = original;
        }
        catch (Exception) { /* The original device may have been disconnected. */ }
        finally { Release(saved); }
    }

    private static void Release(IOutput? value)
    {
        try { value?.Dispose(); } catch (Exception) { }
    }
    public void Dispose() => End();
}
