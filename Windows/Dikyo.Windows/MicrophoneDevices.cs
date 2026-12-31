using System;
using System.Collections.Generic;
using System.Linq;
using System.Runtime.InteropServices;
using NAudio.Wave;

namespace Dikyo.Windows;

internal sealed record MicrophoneDevice(string Id, string Name, int Index);

internal static class MicrophoneDevices
{
    public const string SystemDefault="";
    public const string DefaultLabel="Predeterminado del sistema";
    private const uint QueryFunctionInstanceId=0x0800+17;
    private const uint QueryFunctionInstanceIdSize=0x0800+18;

    // The endpoint ID is independent of the transient WaveIn index. Unidentifiable endpoints
    // are not offered as explicit choices; the system-default option remains available.
    [DllImport("winmm.dll", ExactSpelling=true)]
    private static extern uint waveInMessage(IntPtr device, uint msg, IntPtr parameter1, IntPtr parameter2);

    private static string? EndpointId(int index)
    {
        IntPtr sizeBuffer=Marshal.AllocHGlobal(sizeof(uint));
        try
        {
            Marshal.WriteInt32(sizeBuffer,0);
            if(waveInMessage(new IntPtr(index),QueryFunctionInstanceIdSize,sizeBuffer,IntPtr.Zero)!=0) return null;
            int bytes=Marshal.ReadInt32(sizeBuffer);
            if(bytes<2 || bytes>16384 || bytes%2!=0) return null;
            IntPtr buffer=Marshal.AllocHGlobal(bytes);
            try
            {
                if(waveInMessage(new IntPtr(index),QueryFunctionInstanceId,buffer,new IntPtr(bytes))!=0) return null;
                var value=Marshal.PtrToStringUni(buffer,bytes/2)?.TrimEnd('\0');
                return string.IsNullOrWhiteSpace(value)?null:value;
            }
            finally { Marshal.FreeHGlobal(buffer); }
        }
        finally { Marshal.FreeHGlobal(sizeBuffer); }
    }

    public static IReadOnlyList<MicrophoneDevice> Available()
    {
        var result=new List<MicrophoneDevice>();
        for(int index=0;index<WaveIn.DeviceCount;index++)
        {
            // A device can disappear during enumeration; skip that endpoint rather than reusing an index.
            try
            {
                if(EndpointId(index) is string id)
                {
                    string name=WaveIn.GetCapabilities(index).ProductName;
                    if(string.Equals(EndpointId(index),id,StringComparison.OrdinalIgnoreCase))
                        result.Add(new(id,name,index));
                }
            }
            catch(NAudio.MmException) { }
        }
        return result.DistinctBy(d=>d.Id,StringComparer.OrdinalIgnoreCase).OrderBy(d=>d.Name).ToArray();
    }

    public static int Resolve(string selection,IReadOnlyList<MicrophoneDevice> devices)
    {
        if(selection==SystemDefault) return -1; // WAVE_MAPPER follows the OS default on every start.
        var match=devices.FirstOrDefault(d=>d.Id.Equals(selection,StringComparison.OrdinalIgnoreCase));
        if(match is null) throw new InvalidOperationException("El micrófono seleccionado no está conectado. Elige otro o reconéctalo.");
        return match.Index;
    }

    public static bool Matches(string selection,int index) =>
        selection==SystemDefault || string.Equals(EndpointId(index),selection,StringComparison.OrdinalIgnoreCase);
}

internal static class MicrophoneMeter
{
    // -60 dBFS is mapped to 0, 0 dBFS to 1. Silence is 0.
    public static double Level(double sumSquares,int count)
    {
        if(count<=0 || !double.IsFinite(sumSquares) || sumSquares<=0) return 0;
        return Math.Clamp((20*Math.Log10(Math.Sqrt(sumSquares/count))+60)/60,0,1);
    }
}

internal enum MicrophonePreviewState { Idle,Listening,Stopping }
internal static class MicrophonePreviewPolicy
{
    public static readonly TimeSpan Timeout=TimeSpan.FromSeconds(30);
    public static bool MayStart(MicrophonePreviewState preview,bool dictationIdle) =>
        preview==MicrophonePreviewState.Idle && dictationIdle;
    public static bool Expired(TimeSpan elapsed)=>elapsed>=Timeout;
}
