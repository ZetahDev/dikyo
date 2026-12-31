using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Dikyo.Windows;

internal sealed record HistoryEntry(Guid Id,DateTimeOffset Date,string Text)
{
    public string Display => Date.ToLocalTime().ToString("g")+" · "+Text;
}

internal static class HistoryPrivacy
{
    // Conservative heuristics; arbitrary sensitive prose cannot be reliably identified.
    private static readonly Regex Sensitive = new(@"(?i)(password|passcode|passwd|contrase(?:ñ|n)a|clave\s+(?:secreta|de\s+acceso)|api[ _-]?key|token\s*(?:de\s+acceso|[:=])|private\s+key|clave\s+privada|\b(?:pin|otp|passphrase|secret|secreto|bearer)\b|c[oó]digo\s+(?:de\s+)?(?:verificaci[oó]n|seguridad)|\b(?:sk|ghp|gho|xox[baprs])[-_][a-z0-9_-]{12,}|\b(?:\d[ -]?){12,19}\b|^\s*\d{4,8}\s*$|\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\b)",RegexOptions.CultureInvariant);
    public static bool PermitsTransformation(string source,string output)=>Permits(source)&&Permits(output);
    public static bool Permits(string? text) => !string.IsNullOrWhiteSpace(text) && Encoding.UTF8.GetByteCount(text)<=16384 && !Sensitive.IsMatch(text);
}

internal sealed class HistoryStore
{
    public static readonly int[] Retentions=[1,7,30];
    public const int MaxCount=200, MaxBytes=1_048_576;
    private readonly string file;
    private readonly Func<DateTimeOffset> now;
    private List<HistoryEntry> entries=[];
    private Guid permission=Guid.NewGuid();

    public bool Enabled { get; private set; }
    public int RetentionDays { get; private set; }
    public IReadOnlyList<HistoryEntry> Entries=>entries;
    public string? Message { get; private set; }

    public HistoryStore(bool enabled,int days,string? file=null,Func<DateTimeOffset>? now=null)
    {
        this.file=file??Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"Dikyo","History","history.json");
        this.now=now??(()=>DateTimeOffset.UtcNow);
        Enabled=enabled;
        RetentionDays=Retentions.Contains(days)?days:7;
        RemoveStaleTemps();
        if(Enabled) { Load(); Prune(); }
        else Clear();
    }

    public void SetEnabled(bool value)
    {
        if(value==Enabled) return;
        Enabled=value;
        permission=Guid.NewGuid();
        Clear();
    }

    public void SetRetention(int days)
    {
        if(!Retentions.Contains(days)) return;
        RetentionDays=days;
        Prune();
    }

    public Guid? Begin(bool safeTarget)=>Enabled && safeTarget?permission:null;

    public void Record(string text,Guid? ticket,bool safeTarget)
    {
        if(!Enabled||ticket!=permission||!safeTarget||!HistoryPrivacy.Permits(text)) return;
        Persist(Bounded(new[]{new HistoryEntry(Guid.NewGuid(),now(),text)}.Concat(entries)));
    }

    public IReadOnlyList<HistoryEntry> Search(string query)
    {
        string term=query.Trim();
        return entries.Where(e=>term.Length==0 || e.Text.Contains(term,StringComparison.CurrentCultureIgnoreCase)).ToArray();
    }

    public void Remove(Guid id)=>Persist(entries.Where(e=>e.Id!=id).ToList());
    public void Clear() { Persist([]); RemoveStaleTemps(); }
    public void Prune()
    {
        var next=Enabled?Bounded(entries):[];
        if(!next.SequenceEqual(entries)||Message is not null) { Persist(next); RemoveStaleTemps(); }
    }

    private List<HistoryEntry> Bounded(IEnumerable<HistoryEntry> source)
    {
        var cutoff=now().AddDays(-RetentionDays);
        var next=source.Where(e=>e.Date>=cutoff).OrderByDescending(e=>e.Date)
            .Take(MaxCount).ToList();
        while(next.Count>0 && JsonSerializer.SerializeToUtf8Bytes(next).Length>MaxBytes) next.RemoveAt(next.Count-1);
        return next;
    }

    private void RemoveStaleTemps()
    {
        try
        {
            string folder=Path.GetDirectoryName(file)!;
            if(Directory.Exists(folder))
                foreach(var temp in Directory.EnumerateFiles(folder,".history-*.tmp")) File.Delete(temp);
        }
        catch(Exception ex) when(ex is IOException or UnauthorizedAccessException) { Message="No se pudieron eliminar los archivos temporales del historial."; }
    }

    private void Load()
    {
        try
        {
            if(!File.Exists(file)) return;
            if(new FileInfo(file).Length>MaxBytes) throw new IOException();
            entries=JsonSerializer.Deserialize<List<HistoryEntry>>(File.ReadAllBytes(file))??[];
            // Corrupt or malicious null rows are not usable.
            var sanitized=entries.Where(e=>e is not null && HistoryPrivacy.Permits(e.Text)).ToList();
            if(sanitized.Count!=entries.Count) Persist(sanitized);
            else entries=sanitized;
        }
        catch(Exception ex) when(ex is IOException or JsonException or UnauthorizedAccessException)
        {
            Clear();
            Message="No se pudo leer el historial anterior.";
        }
    }

    private void Persist(List<HistoryEntry> next)
    {
        string? temp=null;
        try
        {
            if(next.Count==0) { if(Directory.Exists(Path.GetDirectoryName(file))) File.Delete(file); }
            else
            {
                string folder=Path.GetDirectoryName(file)!;
                Directory.CreateDirectory(folder);
                byte[] data=JsonSerializer.SerializeToUtf8Bytes(next);
                if(data.Length>MaxBytes) throw new IOException();
                temp=Path.Combine(folder,".history-"+Guid.NewGuid()+".tmp");
                using(var stream=new FileStream(temp,FileMode.CreateNew,FileAccess.Write,FileShare.None))
                    stream.Write(data);
                File.Move(temp,file,true);
            }
            entries=next; Message=null;
        }
        catch(Exception ex) when(ex is IOException or UnauthorizedAccessException)
        {
            entries=next;
            Message="No se pudo actualizar el historial en disco. Comprueba los permisos y vuelve a intentarlo.";
        }
        finally
        {
            if(temp is not null)
                try { File.Delete(temp); } catch(Exception ex) when(ex is IOException or UnauthorizedAccessException) { }
        }
    }
}
