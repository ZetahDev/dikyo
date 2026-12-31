using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Dikyo.Windows;

/// <summary>Versioned dictionary rules only; shared with the macOS client.</summary>
internal static class PortableDictionary
{
    public const string Format = "dikyo.dictionary";
    public const int Version = 1, MaximumEntries = 500, MaximumBytes = 1_048_576;
    internal sealed record MergeResult(List<VocabularyEntry> Entries, int Added, int Skipped);
    private static readonly Regex Tokens = new(@"[\p{L}\p{N}_]", RegexOptions.CultureInvariant);

    public static string Key(string term)
    {
        var result = new StringBuilder();
        foreach (var rune in term.Normalize(NormalizationForm.FormC).EnumerateRunes())
            result.Append(Rune.ToUpperInvariant(rune).ToString());
        return result.ToString().Normalize(NormalizationForm.FormC);
    }

    public static VocabularyEntry ValidateRule(string spokenForm, string spelling)
    {
        static string Term(string term)
        {
            if (term is null || term.Any(c => c < 32 || c is >= '\u007f' and <= '\u009f' || c is '\u2028' or '\u2029'))
                throw new InvalidDataException("Hay una palabra o frase inválida.");
            var value = term.Trim().Normalize(NormalizationForm.FormC);
            if (new StringInfo(value).LengthInTextElements > 64 || value.Length > 256 || !Tokens.IsMatch(value))
                throw new InvalidDataException("Hay una palabra o frase inválida. Usa hasta 64 caracteres.");
            return value;
        }
        return new(Term(spokenForm), Term(spelling));
    }

    private static List<VocabularyEntry> Validate(IEnumerable<VocabularyEntry> rules)
    {
        var entries = new List<VocabularyEntry>();
        var seen = new HashSet<string>(StringComparer.Ordinal);
        foreach (var raw in rules)
        {
            if (entries.Count >= MaximumEntries)
                throw new InvalidDataException("El diccionario admite hasta 500 entradas.");
            var rule = ValidateRule(raw.SpokenForm, raw.Spelling);
            if (!seen.Add(Key(rule.SpokenForm)))
                throw new InvalidDataException("El archivo contiene formas reconocidas duplicadas.");
            entries.Add(rule);
        }
        return entries;
    }

    public static List<VocabularyEntry> Decode(byte[] bytes)
    {
        if (bytes.Length > MaximumBytes) throw new InvalidDataException("El archivo supera 1 MiB.");
        // UTF-8 BOM is optional in text exports on Windows.
        ReadOnlyMemory<byte> data = bytes;
        if (bytes.AsSpan().StartsWith(new byte[]{0xef,0xbb,0xbf})) data = data[3..];
        try
        {
            using var document = JsonDocument.Parse(data);
            var root = document.RootElement;
            if (root.GetProperty("format").GetString() != Format ||
                root.GetProperty("version").GetInt32() != Version)
                throw new InvalidDataException("El archivo no es un diccionario Dikyo compatible (versión 1).");
            var items = root.GetProperty("entries");
            if (items.GetArrayLength() > MaximumEntries) throw new InvalidDataException("El diccionario admite hasta 500 entradas.");
            var rules = new List<VocabularyEntry>();
            foreach (var item in items.EnumerateArray())
            {
                var spoken = item.GetProperty("spokenForm").GetString();
                var spelling = item.GetProperty("spelling").GetString();
                if (spoken is null || spelling is null) throw new InvalidDataException("Hay una palabra o frase inválida.");
                rules.Add(new(spoken, spelling));
            }
            return Validate(rules);
        }
        catch (Exception ex) when (ex is JsonException or InvalidOperationException or FormatException or KeyNotFoundException or ArgumentException)
        {
            throw new InvalidDataException("El archivo no es un diccionario Dikyo compatible (versión 1).", ex);
        }
    }

    public static byte[] Encode(IEnumerable<VocabularyEntry> entries)
    {
        var rules = Validate(entries);
        byte[] data = JsonSerializer.SerializeToUtf8Bytes(new
        {
            format = Format, version = Version,
            entries = rules.Select(e => new { spokenForm = e.SpokenForm, spelling = e.Spelling })
        }, new JsonSerializerOptions { WriteIndented = true, Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping });
        if (data.Length > MaximumBytes) throw new InvalidDataException("El archivo supera 1 MiB.");
        return data;
    }

    public static MergeResult Merge(IEnumerable<VocabularyEntry> imported, IEnumerable<VocabularyEntry> existing)
    {
        var rules = Validate(imported);
        var entries = existing.ToList();
        int originalCount = entries.Count;
        var seen = new HashSet<string>(entries.Select(e => Key(e.SpokenForm)), StringComparer.Ordinal);
        foreach (var rule in rules)
            if (seen.Add(Key(rule.SpokenForm))) entries.Add(rule);
        if (entries.Count > MaximumEntries) throw new InvalidDataException("El diccionario admite hasta 500 entradas.");
        int added = entries.Count - originalCount;
        return new(entries, added, rules.Count-added);
    }

    public static List<VocabularyEntry> Read(string path)
    {
        using var stream = File.OpenRead(path);
        byte[] bytes = new byte[MaximumBytes+1];
        int count = 0, read;
        while (count < bytes.Length && (read = stream.Read(bytes, count, bytes.Length-count)) != 0)
            count += read;
        return Decode(bytes[..count]);
    }

    public static void Write(string path, IEnumerable<VocabularyEntry> entries)
    {
        byte[] data = Encode(entries);
        string full = Path.GetFullPath(path);
        string temp = Path.Combine(Path.GetDirectoryName(full)!, "." + Guid.NewGuid().ToString("N") + ".tmp");
        try
        {
            using (var stream = new FileStream(temp, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                stream.Write(data);
                stream.Flush(flushToDisk:true);
            }
            File.Move(temp, full, overwrite:true);
        }
        finally { if (File.Exists(temp)) File.Delete(temp); }
    }
}
