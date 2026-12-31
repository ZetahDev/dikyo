using System;
using System.IO;
using System.Text.Json;
using NAudio.CoreAudioApi;

namespace Dikyo.Windows;

/// <summary>Owns a temporary reduction of multimedia output, not the microphone.</summary>
internal sealed class OutputDucking : IDisposable
{
    internal interface IOutput : IDisposable
    {
        string Id { get; }
        float Volume { get; set; }
    }

    internal sealed record Recovery(string Id,float Original,float Lowered)
    {
        internal bool Valid => !string.IsNullOrWhiteSpace(Id) && float.IsFinite(Original) &&
            float.IsFinite(Lowered) && Lowered>=0 && Lowered<Original && Original<=1;
    }

    internal interface IJournal : IDisposable
    {
        Recovery? Load();
        void Save(Recovery? record);
    }

    private sealed class Endpoint : IOutput
    {
        private readonly MMDevice device;
        internal Endpoint(string? id = null)
        {
            using var enumerator = new MMDeviceEnumerator();
            device = id is null
                ? enumerator.GetDefaultAudioEndpoint(DataFlow.Render, Role.Multimedia)
                : enumerator.GetDevice(id);
            if(device.DataFlow!=DataFlow.Render)
            {
                device.Dispose();
                throw new InvalidOperationException("Not an output endpoint");
            }
        }
        public string Id => device.ID;
        public float Volume
        {
            get => device.AudioEndpointVolume.MasterVolumeLevelScalar;
            set => device.AudioEndpointVolume.MasterVolumeLevelScalar = value;
        }
        public void Dispose() => device.Dispose();
    }

    private readonly Func<IOutput> open;
    private readonly Func<string,IOutput> resolve;
    private readonly IJournal journal;
    private Recovery? active;

    public OutputDucking() : this(()=>new Endpoint(),id=>new Endpoint(id),new FileVolumeJournal()) { }
    internal OutputDucking(Func<IOutput> open,Func<string,IOutput> resolve,IJournal journal)
    { this.open=open; this.resolve=resolve; this.journal=journal; }

    public bool HasPendingRecovery
    {
        get { try { return active is null && journal.Load() is not null; } catch(Exception) { return false; } }
    }

    public bool Recover(bool restore)
    {
        if(active is not null)return false;
        try
        {
            var record=journal.Load();
            if(record is null)return true;
            var unresolved=restore?RecoverableRemainder(record):null;
            journal.Save(unresolved);
            return unresolved is null;
        }
        catch(Exception) { return false; }
    }

    public void Begin(float fraction)
    {
        if(active is not null || !float.IsFinite(fraction) || fraction<0 || fraction>=1)return;
        IOutput? candidate=null;
        try
        {
            if(journal.Load() is not null)return;
            candidate=open();
            float original=candidate.Volume;
            if(!float.IsFinite(original)||original<=0||original>1)return;
            var record=new Recovery(candidate.Id,original,original*fraction);
            if(!record.Valid)return;
            journal.Save(record); // write ahead; do not touch output if persistence fails
            active=record;
            candidate.Volume=record.Lowered;
            float applied=candidate.Volume;
            if(!float.IsFinite(applied)||applied<0||applied>1)return;
            if(Math.Abs(applied-original)<0.0005f)
            {
                journal.Save(null); active=null; return;
            }
            if(applied<original)
            {
                var actual=record with { Lowered=applied };
                try { journal.Save(actual); active=actual; }
                catch(Exception)
                {
                    // This rounded level could not be journaled: undo it if it is still ours.
                    if(Math.Abs(candidate.Volume-applied)<0.0005f)
                    {
                        candidate.Volume=original;
                        if(Math.Abs(candidate.Volume-applied)>=0.0005f)
                        { active=null; journal.Save(null); }
                    }
                }
            }
        }
        catch(Exception) { /* Missing output or storage: dictation remains available. */ }
        finally { Release(candidate); }
    }

    public void End()
    {
        var record=active; active=null;
        if(record is null)return;
        try { journal.Save(RecoverableRemainder(record)); }
        catch(Exception) { /* Stale recovery file remains safe; it is checked against the actual endpoint. */ }
    }

    private Recovery? RecoverableRemainder(Recovery record)
    {
        IOutput? saved=null;
        try
        {
            if(!record.Valid)return null;
            saved=resolve(record.Id);
            if(!string.Equals(saved.Id,record.Id,StringComparison.Ordinal))return record;
            float current=saved.Volume;
            if(!float.IsFinite(current))return record;
            if(Math.Abs(current-record.Lowered)>=0.0005f)return null;
            saved.Volume=record.Original;
            return Math.Abs(saved.Volume-record.Lowered)<0.0005f?record:null;
        }
        catch(Exception) { return record; }
        finally { Release(saved); }
    }

    private static void Release(IOutput? value)
    { try { value?.Dispose(); } catch(Exception) { } }
    public void Dispose() { End(); journal.Dispose(); }

    internal sealed class FileVolumeJournal : IJournal
    {
        private readonly string path;
        private readonly FileStream? mutex;

        public FileVolumeJournal(string? directory=null)
        {
            directory??=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"Dikyo");
            path=Path.Combine(directory,"volume-recovery.json");
            try
            {
                Directory.CreateDirectory(directory);
                mutex=new FileStream(Path.Combine(directory,"volume-recovery.lock"),FileMode.OpenOrCreate,FileAccess.ReadWrite,FileShare.None);
            }
            catch(Exception) { /* Another instance or unavailable storage: fail closed. */ }
        }

        public Recovery? Load()
        {
            if(mutex is null)throw new IOException("Recovery journal unavailable");
            if(!File.Exists(path))return null;
            if(new FileInfo(path).Length>64*1024)throw new IOException("Invalid recovery journal");
            var record=JsonSerializer.Deserialize<Recovery>(File.ReadAllText(path));
            if(record is null || !record.Valid)throw new IOException("Invalid recovery journal");
            return record;
        }

        public void Save(Recovery? record)
        {
            if(mutex is null)throw new IOException("Recovery journal unavailable");
            if(record is null) { File.Delete(path); return; }
            string temporary=path+".tmp";
            try
            {
                using(var stream=new FileStream(temporary,FileMode.Create,FileAccess.Write,FileShare.None))
                {
                    JsonSerializer.Serialize(stream,record);
                    stream.Flush(flushToDisk:true);
                }
                File.Move(temporary,path,overwrite:true);
            }
            finally { if(File.Exists(temporary))File.Delete(temporary); }
        }

        public void Dispose()=>mutex?.Dispose();
    }
}
