using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text.RegularExpressions;

namespace Dikyo.Windows;

internal enum WritingStyle { General, PersonalChat, WorkChat, Email, Developer }

internal static class WritingStyles
{
    internal static string Key(WritingStyle style) => style switch
    {
        WritingStyle.PersonalChat => "personalChat", WritingStyle.WorkChat => "workChat",
        WritingStyle.Email => "email", WritingStyle.Developer => "developer", _ => "general"
    };

    internal static bool TryParseKey(string? key, out WritingStyle style)
    {
        style = key switch
        {
            "personalChat" => WritingStyle.PersonalChat, "workChat" => WritingStyle.WorkChat,
            "email" => WritingStyle.Email, "developer" => WritingStyle.Developer, _ => WritingStyle.General
        };
        return Key(style) == key;
    }

    internal static string Title(WritingStyle style) => style switch
    {
        WritingStyle.PersonalChat => "Chat personal", WritingStyle.WorkChat => "Chat de trabajo",
        WritingStyle.Email => "Correo", WritingStyle.Developer => "Desarrollo", _ => "General (sin estilo adicional)"
    };

    // These fixed instructions are the only contextual information passed to the model.
    internal static string Instruction(WritingStyle style) => style switch
    {
        WritingStyle.PersonalChat => "Keep the tone natural and conversational. Avoid adding greetings, emoji, or affection not dictated.",
        WritingStyle.WorkChat => "Use a clear, approachable workplace tone. Preserve explicit requests and commitments; do not invent next steps.",
        WritingStyle.Email => "Use clear, professional phrasing and punctuation. Preserve the original level of formality; do not add a subject, salutation, or signature.",
        WritingStyle.Developer => "Keep technical phrasing concise. Preserve code, commands, paths, capitalization, identifiers, and formatting; do not explain or expand them.",
        _ => ""
    };
}

internal static class AppWritingContext
{
    internal const int MaximumOverrides = 100;
    private static readonly IReadOnlyDictionary<string, WritingStyle> BuiltIn = new Dictionary<string, WritingStyle>
    {
        ["whatsapp"]=WritingStyle.PersonalChat, ["telegram"]=WritingStyle.PersonalChat,
        ["signal"]=WritingStyle.PersonalChat, ["discord"]=WritingStyle.PersonalChat,
        ["slack"]=WritingStyle.WorkChat, ["teams"]=WritingStyle.WorkChat,
        ["ms-teams"]=WritingStyle.WorkChat, ["zoom"]=WritingStyle.WorkChat,
        ["outlook"]=WritingStyle.Email, ["olk"]=WritingStyle.Email, ["thunderbird"]=WritingStyle.Email,
        ["code"]=WritingStyle.Developer, ["code - insiders"]=WritingStyle.Developer, ["cursor"]=WritingStyle.Developer,
        ["codex"]=WritingStyle.Developer, ["devenv"]=WritingStyle.Developer, ["windowsterminal"]=WritingStyle.Developer,
        ["cmd"]=WritingStyle.Developer, ["powershell"]=WritingStyle.Developer, ["pwsh"]=WritingStyle.Developer,
        ["idea64"]=WritingStyle.Developer, ["pycharm64"]=WritingStyle.Developer,
        ["webstorm64"]=WritingStyle.Developer, ["rider64"]=WritingStyle.Developer,
        ["studio64"]=WritingStyle.Developer
    };

    // Process base name only, not executable path or command line. Accept optional .exe suffix.
    internal static string? NormalizeIdentifier(string? raw)
    {
        if (raw is null) return null;
        string value = raw.Trim().ToLowerInvariant();
        if(value.EndsWith(".exe",StringComparison.Ordinal)) value=value[..^4];
        return value.Length is >0 and <=200 && Regex.IsMatch(value,@"\A[a-z0-9][a-z0-9 ._-]*\z") && !value.EndsWith(' ')
            ? value : null;
    }

    internal static Dictionary<string,string> ValidateOverrides(IReadOnlyDictionary<string,string>? raw)
    {
        var result=new Dictionary<string,string>(StringComparer.Ordinal);
        if(raw is null) return result;
        foreach(var entry in raw.OrderBy(pair=>pair.Key,StringComparer.Ordinal))
        {
            if(result.Count>=MaximumOverrides) break;
            if(NormalizeIdentifier(entry.Key) is string key && WritingStyles.TryParseKey(entry.Value,out _))
                result[key]=entry.Value;
        }
        return result;
    }

    internal static WritingStyle StyleFor(string? raw, IReadOnlyDictionary<string,string>? overrides)
    {
        if(NormalizeIdentifier(raw) is not string key) return WritingStyle.General;
        if(overrides is not null && overrides.TryGetValue(key,out var value) && WritingStyles.TryParseKey(value,out var style))
            return style;
        return BuiltIn.TryGetValue(key,out style)?style:WritingStyle.General;
    }

    internal static WritingStyle Capture(bool enabled, IReadOnlyDictionary<string,string>? overrides, Func<string?> identity) =>
        enabled ? StyleFor(identity(),overrides) : WritingStyle.General;

    internal static string? ForegroundIdentity()
    {
        try
        {
            IntPtr hwnd=GetForegroundWindow();
            if(hwnd==IntPtr.Zero) return null;
            _=GetWindowThreadProcessId(hwnd,out uint pid);
            if(pid==0 || pid>int.MaxValue || pid==Environment.ProcessId) return null;
            using var process=Process.GetProcessById((int)pid);
            return process.ProcessName;
        }
        catch(Exception ex) when(ex is ArgumentException or InvalidOperationException or Win32Exception or NotSupportedException or System.Security.SecurityException)
        { return null; }
    }

    [DllImport("user32.dll")] private static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr hwnd,out uint pid);
}
