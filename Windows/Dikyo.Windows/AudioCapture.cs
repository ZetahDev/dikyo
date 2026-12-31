using System;
using System.Buffers.Binary;
using System.Collections.Generic;
using System.Threading.Tasks;
using NAudio.Wave;

namespace Dikyo.Windows;

/// <summary>Record at 16 kHz PCM mono only while explicitly dictating; no file is written.</summary>
public sealed class AudioCapture : IDisposable
{
    private const int MaxSamples = 16000 * 300;
    private readonly object gate = new();
    private WaveInEvent? input;
    private List<float> samples = [];
    private TaskCompletionSource<Exception?>? stopped;

    public static IReadOnlyList<(int Id, string Name)> Devices()
    {
        List<(int, string)> devices = [];
        for (int i = 0; i < WaveIn.DeviceCount; i++)
            devices.Add((i, WaveIn.GetCapabilities(i).ProductName));
        return devices;
    }

    public void Start(int deviceId)
    {
        if (input is not null) throw new InvalidOperationException("Ya se está grabando.");
        var capture = new WaveInEvent
        {
            DeviceNumber = deviceId, WaveFormat = new WaveFormat(16000, 16, 1),
            BufferMilliseconds = 50, NumberOfBuffers = 3
        };
        lock (gate) { samples = []; }
        stopped = new(TaskCreationOptions.RunContinuationsAsynchronously);
        capture.DataAvailable += OnData;
        capture.RecordingStopped += OnStopped;
        input = capture;
        try { capture.StartRecording(); }
        catch { input = null; capture.Dispose(); throw; }
    }

    private void OnData(object? sender, WaveInEventArgs e)
    {
        lock (gate)
        {
            int length = Math.Min(e.BytesRecorded / 2, MaxSamples - samples.Count);
            for (int i = 0; i < length; i++) samples.Add(BinaryPrimitives.ReadInt16LittleEndian(e.Buffer.AsSpan(i*2,2)) / 32768f);
        }
    }

    private void OnStopped(object? sender, StoppedEventArgs e) => stopped?.TrySetResult(e.Exception);

    public async Task<float[]> StopAsync()
    {
        var capture = input;
        if (capture is null) return [];
        try
        {
            capture.StopRecording();
            if (stopped is not null && await stopped.Task.WaitAsync(TimeSpan.FromSeconds(5)) is Exception error)
                throw error;
            lock (gate) return samples.ToArray();
        }
        finally
        {
            capture.DataAvailable -= OnData;
            capture.RecordingStopped -= OnStopped;
            capture.Dispose();
            input = null;
            lock (gate) samples.Clear();
        }
    }

    public void Dispose()
    {
        if (input is { } capture)
        {
            capture.DataAvailable -= OnData;
            capture.RecordingStopped -= OnStopped;
            capture.Dispose();
            input = null;
        }
        lock (gate) samples.Clear();
    }
}
