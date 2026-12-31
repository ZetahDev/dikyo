using System;
using System.Buffers.Binary;
using System.Collections.Generic;
using System.Diagnostics;
using System.Threading;
using System.Threading.Tasks;
using NAudio.Wave;

namespace Dikyo.Windows;

/// <summary>Per-recording completion gate; distinguishes intentional stops and device failure.</summary>
internal sealed class CaptureCompletion
{
    private readonly TaskCompletionSource<Exception?> stopped = new(TaskCreationOptions.RunContinuationsAsynchronously);
    // 0: active, 1: intentional stop requested, 2: completed normally, 3: interrupted.
    private int state;
    private long lastFrame = Stopwatch.GetTimestamp();
    public Guid Id { get; } = Guid.NewGuid();
    public Task<Exception?> Task => stopped.Task;
    public bool Interrupted => Volatile.Read(ref state)==3;
    public void RequestStop() => Interlocked.CompareExchange(ref state,1,0);
    public void ReceivedFrames(long timestamp) => Interlocked.Exchange(ref lastFrame,timestamp);
    public bool MissingFrames(long timestamp) =>
        Stopwatch.GetElapsedTime(Interlocked.Read(ref lastFrame),timestamp)>=TimeSpan.FromSeconds(3);
    public bool Complete(Exception? error)
    {
        while(true)
        {
            int prior=Volatile.Read(ref state);
            if(prior>=2) return false;
            int next=prior==0?3:2;
            if(Interlocked.CompareExchange(ref state,next,prior)!=prior) continue;
            stopped.TrySetResult(error);
            return next==3;
        }
    }
}

/// <summary>Record at 16 kHz PCM mono only while explicitly dictating; no file is written.</summary>
public sealed class AudioCapture : IDisposable
{
    private const int MaxSamples = 16000 * 300;
    private readonly object gate = new();
    private WaveInEvent? input;
    private List<float> samples = [];
    private CaptureCompletion? completion;
    private bool monitorOnly;
    private double meterLevel;
    public event Action<Guid, Exception?>? UnexpectedStop;

    public Guid Start(string deviceSelection, bool preview=false)
    {
        if (input is not null) throw new InvalidOperationException("Ya se está grabando.");
        int deviceId=MicrophoneDevices.Resolve(deviceSelection,MicrophoneDevices.Available());
        if(!MicrophoneDevices.Matches(deviceSelection,deviceId)) throw new InvalidOperationException("El micrófono cambió antes de iniciar.");
        var capture = new WaveInEvent
        {
            DeviceNumber = deviceId, WaveFormat = new WaveFormat(16000, 16, 1),
            BufferMilliseconds = 50, NumberOfBuffers = 3
        };
        lock (gate) { samples = []; monitorOnly=preview; meterLevel=0; }
        var session = new CaptureCompletion();
        completion = session;
        capture.DataAvailable += OnData;
        capture.RecordingStopped += OnStopped;
        input = capture;
        try
        {
            capture.StartRecording();
            if(!MicrophoneDevices.Matches(deviceSelection,deviceId)) throw new InvalidOperationException("El micrófono cambió al iniciar.");
        }
        catch
        {
            session.RequestStop();
            capture.DataAvailable -= OnData; capture.RecordingStopped -= OnStopped;
            input = null; completion = null; capture.Dispose(); throw;
        }
        return session.Id;
    }

    private void OnData(object? sender, WaveInEventArgs e)
    {
        lock (gate)
        {
            if (!ReferenceEquals(sender,input)) return;
            if(e.BytesRecorded>0) completion?.ReceivedFrames(Stopwatch.GetTimestamp());
            if(monitorOnly)
            {
                double sum=0;
                int count=e.BytesRecorded/2;
                for(int i=0;i<count;i++)
                {
                    double value=BinaryPrimitives.ReadInt16LittleEndian(e.Buffer.AsSpan(i*2,2))/32768.0;
                    sum+=value*value;
                }
                meterLevel=MicrophoneMeter.Level(sum,count);
                return;
            }
            int length = Math.Min(e.BytesRecorded / 2, MaxSamples - samples.Count);
            for (int i = 0; i < length; i++) samples.Add(BinaryPrimitives.ReadInt16LittleEndian(e.Buffer.AsSpan(i*2,2)) / 32768f);
        }
    }

    private void OnStopped(object? sender, StoppedEventArgs e)
    {
        var session = completion;
        if (ReferenceEquals(sender,input) && session is not null && session.Complete(e.Exception))
            UnexpectedStop?.Invoke(session.Id,e.Exception);
    }

    public bool HasInterrupted(Guid id)
    {
        var session=completion;
        return session is not null && session.Id==id &&
            (session.Interrupted || session.MissingFrames(Stopwatch.GetTimestamp()));
    }

    public double MeterLevel { get { lock(gate) return meterLevel; } }

    public async Task<float[]> StopAsync()
    {
        var capture = input;
        var session = completion;
        if (capture is null || session is null) return [];
        session.RequestStop();
        try
        {
            if (!session.Task.IsCompleted) capture.StopRecording();
            if (await session.Task.WaitAsync(TimeSpan.FromSeconds(5)) is Exception error)
                throw error;
            if(session.Interrupted) throw new InvalidOperationException("El micrófono dejó de responder.");
            lock (gate) return samples.ToArray();
        }
        finally
        {
            capture.DataAvailable -= OnData;
            capture.RecordingStopped -= OnStopped;
            capture.Dispose();
            input = null; completion = null;
            lock (gate) { samples.Clear(); meterLevel=0; }
        }
    }

    public void Dispose()
    {
        completion?.RequestStop();
        if (input is { } capture)
        {
            capture.DataAvailable -= OnData;
            capture.RecordingStopped -= OnStopped;
            capture.Dispose();
            input = null; completion = null;
        }
        lock (gate) { samples.Clear(); meterLevel=0; }
    }
}
