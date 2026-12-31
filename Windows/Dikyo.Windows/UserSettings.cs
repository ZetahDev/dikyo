using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Dikyo.Windows;

public sealed record VocabularyEntry(string SpokenForm, string Spelling);

public sealed class UserSettings
{
    public string Language { get; set; } = "es";
    public string MicrophoneDeviceId { get; set; } = "";
    public bool AutoInsert { get; set; } = true;
    public bool Sound { get; set; } = true;
    public string PolishMode { get; set; } = "off";
    public string PolishModel { get; set; } = "";
    public bool AppWritingStyles { get; set; }
    public Dictionary<string,string> AppStyleOverrides { get; set; } = new();
    public bool DuckAudio { get; set; } = true;
    public int DuckPercent { get; set; } = 15;
    public bool HistoryEnabled { get; set; }
    public int HistoryRetentionDays { get; set; } = 7;
    public bool LearnCorrections { get; set; }
    public int ObservationSeconds { get; set; } = 30;
    public bool HoldToRecord { get; set; }
    public uint HotKeyModifiers { get; set; } = 0x0001 | 0x0002; // Alt + Ctrl
    public uint HotKeyCode { get; set; } = 0x20; // Space
    public uint EditHotKeyModifiers { get; set; } = 0x0001 | 0x0002;
    public uint EditHotKeyCode { get; set; } = 0x45; // E
    public List<VocabularyEntry> Vocabulary { get; set; } = [];
    private static string SettingsPath => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Dikyo", "settings.json");

    public static UserSettings Load()
    {
        try
        {
            var settings=JsonSerializer.Deserialize<UserSettings>(File.ReadAllText(SettingsPath)) ?? new();
            settings.AppStyleOverrides=AppWritingContext.ValidateOverrides(settings.AppStyleOverrides);
            return settings;
        }
        catch (Exception ex) when (ex is IOException or JsonException or UnauthorizedAccessException) { return new(); }
    }
    public void Save()
    {
        Directory.CreateDirectory(Path.GetDirectoryName(SettingsPath)!);
        string temp = SettingsPath + ".tmp";
        File.WriteAllText(temp, JsonSerializer.Serialize(this, new JsonSerializerOptions { WriteIndented = true }));
        File.Move(temp, SettingsPath, true);
    }
}

public static class VocabularyRules
{
    private static readonly Regex Tokens = new(@"[\p{L}\p{N}_][\p{L}\p{M}\p{N}_]*", RegexOptions.Compiled);
    public static string Hints(IEnumerable<VocabularyEntry> entries) =>
        string.Join(", ", entries.Reverse().Select(entry => entry.Spelling).Distinct(StringComparer.OrdinalIgnoreCase).Take(80));

    public static string Apply(IEnumerable<VocabularyEntry> entries, string input)
    {
        var list = new List<(int Index, int Length, string Text)>();
        foreach (var entry in entries.OrderByDescending(e => e.SpokenForm.Length))
        {
            var tokens = UnicodeWordRules.Tokens(entry.SpokenForm).ToArray();
            if (tokens.Length == 0) continue;
            string term = tokens.Length > 1 ? string.Join(@"[\s\p{P}]+", tokens.Select(Regex.Escape)) : Regex.Escape(entry.SpokenForm);
            string pattern = @"(?<![\p{L}\p{M}\p{N}_])" + term + @"(?![\p{L}\p{M}\p{N}_])";
            foreach (Match match in Regex.Matches(input, pattern, RegexOptions.IgnoreCase | RegexOptions.CultureInvariant))
            {
                if (!UnicodeWordRules.HasBoundaries(input,match.Index,match.Length) || list.Any(r => r.Index < match.Index + match.Length && match.Index < r.Index + r.Length)) continue;
                list.Add((match.Index, match.Length, entry.Spelling));
            }
        }
        foreach (var range in list.OrderByDescending(r => r.Index))
            input = input.Remove(range.Index, range.Length).Insert(range.Index, range.Text);
        return input;
    }

    public static VocabularyEntry? SuggestCorrection(string before, string after)
    {
        var a = Tokens.Matches(before).ToArray();
        var b = Tokens.Matches(after).ToArray();
        int start = 0, suffix = 0;
        while (start < Math.Min(a.Length, b.Length) && a[start].Value == b[start].Value) start++;
        while (suffix < Math.Min(a.Length-start, b.Length-start)
            && a[a.Length-1-suffix].Value == b[b.Length-1-suffix].Value) suffix++;
        int endA = a.Length - suffix, endB = b.Length - suffix;
        if (endA <= start || endB <= start || endA-start > 4 || endB-start > 4) return null;
        string oldTerm = before[a[start].Index..(a[endA-1].Index + a[endA-1].Length)];
        string newTerm = after[b[start].Index..(b[endB-1].Index + b[endB-1].Length)];
        if (oldTerm == newTerm || oldTerm.Length > 64 || newTerm.Length > 64 || oldTerm.Contains('\n') || newTerm.Contains('\n')) return null;
        string x = string.Concat(oldTerm.ToLowerInvariant().Where(char.IsLetterOrDigit));
        string y = string.Concat(newTerm.ToLowerInvariant().Where(char.IsLetterOrDigit));
        if (x.Length < 2 || y.Length < 2) return null;
        int[] row = Enumerable.Range(0, y.Length + 1).ToArray();
        for (int i=0;i<x.Length;i++)
        {
            int[] next = new int[y.Length+1]; next[0]=i+1;
            for (int j=0;j<y.Length;j++) next[j+1]=Math.Min(Math.Min(next[j]+1,row[j+1]+1),row[j]+(x[i]==y[j]?0:1));
            row=next;
        }
        return (double)row[y.Length] / Math.Max(x.Length,y.Length) <= 0.5 ? new(oldTerm,newTerm) : null;
    }
}
