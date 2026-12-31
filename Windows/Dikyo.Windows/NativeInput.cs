using System;
using System.Linq;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Text;
using System.Windows.Interop;
using System.Windows.Threading;

namespace Dikyo.Windows;

internal sealed class HotKey : IDisposable
{
    public const int Message = 0x0312;
    private const int EscapeId = 0x444A;
    private readonly IntPtr hwnd;
    private readonly HwndSource source;
    private readonly Action<ShortcutAction,bool> callback;
    private readonly Func<ShortcutBehavior> behavior;
    private readonly Func<bool> canBegin;
    private readonly Action cancel, suspend;
    private readonly ShortcutGesture gesture = new(), editGesture = new();
    private readonly DispatcherTimer releaseTimer;
    private bool registered, editRegistered, escapeRegistered, sessionRegistered;
    private int nextId=0x444B, id, editId;
    private uint keyCode, editKeyCode;

    public HotKey(Window window, Action<ShortcutAction,bool> callback, Func<ShortcutBehavior> behavior,
                  Func<bool> canBegin, Action cancel, Action suspend)
    {
        hwnd = new WindowInteropHelper(window).EnsureHandle();
        source = HwndSource.FromHwnd(hwnd)!;
        this.callback = callback;
        this.behavior = behavior;
        this.canBegin = canBegin;
        this.cancel = cancel;
        this.suspend = suspend;
        releaseTimer = new DispatcherTimer(DispatcherPriority.Input, window.Dispatcher)
        { Interval = TimeSpan.FromMilliseconds(30) };
        releaseTimer.Tick += (_, _) => PollRelease();
        source.AddHook(WndProc);
        sessionRegistered = WTSRegisterSessionNotification(hwnd, 0);
    }

    // Unique IDs protect against queued messages from an earlier binding.
    private int NextId()
    {
        do { nextId=nextId==0xBFFF?0x444B:nextId+1; }
        while(nextId==id||nextId==editId||nextId==EscapeId);
        return nextId;
    }
    public bool Register(uint modifiers,uint code)
    {
        Unregister();
        id=NextId(); keyCode=code;
        registered=RegisterHotKey(hwnd,id,modifiers|0x4000,code);
        if(registered&&IsPrimaryDown(code)) { gesture.SuppressPress(); releaseTimer.Start(); }
        return registered;
    }
    public void Unregister()
    {
        if(registered) UnregisterHotKey(hwnd,id);
        registered=false;
        Dispatch(gesture.Reset(),false);
        StopTimerIfIdle();
    }
    public bool RegisterEdit(uint modifiers,uint code)
    {
        UnregisterEdit();
        editId=NextId(); editKeyCode=code;
        editRegistered=RegisterHotKey(hwnd,editId,modifiers|0x4000,code);
        if(editRegistered&&IsPrimaryDown(code)) { editGesture.SuppressPress(); releaseTimer.Start(); }
        return editRegistered;
    }
    public void UnregisterEdit()
    {
        if(editRegistered) UnregisterHotKey(hwnd,editId);
        editRegistered=false;
        Dispatch(editGesture.Reset(),true);
        StopTimerIfIdle();
    }
    public bool SetEscapeEnabled(bool enabled)
    {
        if(enabled==escapeRegistered) return true;
        if(enabled) return escapeRegistered=RegisterHotKey(hwnd,EscapeId,0x4000,0x1B);
        if(!UnregisterHotKey(hwnd,EscapeId)) return false;
        escapeRegistered=false;
        return true;
    }
    public void SessionEnded() { gesture.SessionEnded(); editGesture.SessionEnded(); }
    public void CancelHold() { Dispatch(gesture.CancelHold(),false); Dispatch(editGesture.CancelHold(),true); }

    private static bool IsPrimaryDown(uint code)=>(GetAsyncKeyState((int)code)&0x8000)!=0;
    private void Dispatch(ShortcutAction action,bool edit) { if(action!=ShortcutAction.None) callback(action,edit); }
    private void StopTimerIfIdle() { if(!gesture.Pressed&&!editGesture.Pressed) releaseTimer.Stop(); }
    private void PollRelease()
    {
        if(gesture.Pressed) Dispatch(gesture.Release(IsPrimaryDown(keyCode)),false);
        if(editGesture.Pressed) Dispatch(editGesture.Release(IsPrimaryDown(editKeyCode)),true);
        StopTimerIfIdle();
    }
    private IntPtr WndProc(IntPtr _,int message,IntPtr wParam,IntPtr lParam,ref bool handled)
    {
        if(message==Message && registered && wParam.ToInt32()==id)
        {
            handled=true;
            Dispatch(gesture.Press(behavior(),canBegin(),IsPrimaryDown(keyCode)),false);
            if(gesture.Pressed) releaseTimer.Start();
        }
        else if(message==Message && editRegistered && wParam.ToInt32()==editId)
        {
            handled=true;
            Dispatch(editGesture.Press(behavior(),canBegin(),IsPrimaryDown(editKeyCode)),true);
            if(editGesture.Pressed) releaseTimer.Start();
        }
        else if(message==Message && wParam.ToInt32()==EscapeId && escapeRegistered)
        {
            handled=true; cancel();
        }
        else if((message==0x0218 && wParam.ToInt32()==4) ||
                (message==0x02B1 && (wParam.ToInt32() is 2 or 4 or 7)))
        {
            CancelHold(); suspend();
        }
        return IntPtr.Zero;
    }
    public void Dispose()
    {
        SetEscapeEnabled(false);
        UnregisterEdit(); Unregister();
        releaseTimer.Stop();
        if(sessionRegistered) WTSUnRegisterSessionNotification(hwnd);
        sessionRegistered=false;
        source.RemoveHook(WndProc);
    }
    [DllImport("user32.dll",SetLastError=true)] private static extern bool RegisterHotKey(IntPtr hwnd,int id,uint modifier,uint key);
    [DllImport("user32.dll")] private static extern bool UnregisterHotKey(IntPtr hwnd,int id);
    [DllImport("user32.dll")] private static extern short GetAsyncKeyState(int vKey);
    [DllImport("wtsapi32.dll",SetLastError=true)] private static extern bool WTSRegisterSessionNotification(IntPtr hwnd,uint flags);
    [DllImport("wtsapi32.dll")] private static extern bool WTSUnRegisterSessionNotification(IntPtr hwnd);
}

internal enum PasteOutcome { Inserted, Unverified, NoField, FocusChanged, Denied, Disabled }
internal sealed record PasteResult(PasteOutcome Outcome, CorrectionScope? Scope = null);

internal sealed class InsertionTarget
{
    private readonly IntPtr window;
    private readonly AutomationElement element;
    private readonly int[] runtimeId;
    private InsertionTarget(IntPtr window, AutomationElement element, int[] runtimeId)
    { this.window = window; this.element = element; this.runtimeId = runtimeId; }

    public static InsertionTarget? Capture()
    {
        try
        {
            IntPtr window = GetForegroundWindow();
            if (window == IntPtr.Zero) return null;
            _ = GetWindowThreadProcessId(window, out uint pid);
            if (pid == Environment.ProcessId) return null;
            var focused = AutomationElement.FocusedElement;
            if (focused is null || focused.Current.ProcessId != pid || focused.Current.IsPassword) return null;
            if (!focused.Current.IsEnabled || !IsEditable(focused)) return null;
            return new(window, focused, focused.GetRuntimeId());
        }
        catch (Exception ex) when (ex is ElementNotAvailableException or InvalidOperationException or COMException) { return null; }
    }

    private static bool IsEditable(AutomationElement item)
    {
        if(item.TryGetCurrentPattern(ValuePattern.Pattern,out var value)&&value is ValuePattern pattern)
            return !pattern.Current.IsReadOnly;
        // TextPattern does not itself establish that a Document is writable.
        // Accept only an explicit editable control and non-read-only selection.
        if(item.Current.ControlType != ControlType.Edit || !item.TryGetCurrentPattern(TextPattern.Pattern,out var text)
            || text is not TextPattern patternText) return false;
        var ranges=patternText.GetSelection();
        return ranges.Length>0 && ranges.All(r=>r.GetAttributeValue(TextPattern.IsReadOnlyAttribute) is bool readOnly && !readOnly);
    }

    private AutomationElement? Current()
    {
        try
        {
            if (GetForegroundWindow() != window) return null;
            var current = AutomationElement.FocusedElement;
            if (current is null || current.Current.IsPassword || !current.Current.IsEnabled || !IsEditable(current) || !current.GetRuntimeId().SequenceEqual(runtimeId)) return null;
            return current;
        }
        catch (Exception ex) when (ex is ElementNotAvailableException or InvalidOperationException or COMException) { return null; }
    }

    public bool PermitsHistory()
    {
        // Require explicit non-password metadata rather than trusting an
        // editor whose provider does not implement the IsPassword property.
        try
        {
            var current=Current();
            if(current is null || current.GetCurrentPropertyValue(AutomationElement.IsPasswordProperty,true) is not bool password || password) return false;
            if(current.Current.ControlType!=ControlType.Edit) return false;
            return new[]{current.Current.Name,current.Current.AutomationId,current.Current.HelpText}
                .All(label=>string.IsNullOrEmpty(label)||HistoryPrivacy.Permits(label));
        }
        catch(Exception ex) when(ex is ElementNotAvailableException or InvalidOperationException or COMException) { return false; }
    }

    private static string? Snapshot(AutomationElement item)
    {
        try
        {
            if (item.TryGetCurrentPattern(ValuePattern.Pattern,out var value) && value is ValuePattern v) return v.Current.Value;
            if (item.TryGetCurrentPattern(TextPattern.Pattern,out var text) && text is TextPattern t) return t.DocumentRange.GetText(50001);
        }
        catch (Exception ex) when (ex is ElementNotAvailableException or InvalidOperationException or COMException) { }
        return null;
    }

    internal sealed record Selection(string Text, TextPatternRange Range);
    internal Selection? SelectedText()
    {
        var current=Current();
        if(current is null) return null;
        try
        {
            if(!current.TryGetCurrentPattern(TextPattern.Pattern,out var pattern)||pattern is not TextPattern text) return null;
            var ranges=text.GetSelection();
            if(ranges.Length!=1) return null;
            var selected=ranges[0].GetText(12001);
            if(string.IsNullOrWhiteSpace(selected)||Encoding.UTF8.GetByteCount(selected)>12_000 ||
               ranges[0].GetAttributeValue(TextPattern.IsReadOnlyAttribute) is not bool readOnly || readOnly) return null;
            return new(selected,ranges[0].Clone());
        }
        catch(Exception ex) when(ex is ElementNotAvailableException or InvalidOperationException or COMException) { return null; }
    }
    internal bool MatchesSelection(Selection selection)
    {
        var observed=SelectedText();
        try { return observed is not null && observed.Text==selection.Text && observed.Range.Compare(selection.Range); }
        catch(Exception ex) when(ex is ElementNotAvailableException or InvalidOperationException or COMException) { return false; }
    }

    private static string? TextPatternSnapshot(AutomationElement item)
    {
        try
        {
            if(item.TryGetCurrentPattern(TextPattern.Pattern,out var pattern) && pattern is TextPattern text)
            {
                string value=text.DocumentRange.GetText(50001);
                return value.Length<=50000?value:null;
            }
        }
        catch(Exception ex) when(ex is ElementNotAvailableException or InvalidOperationException or COMException) { }
        return null;
    }
    private static string? ExpectedReplacement(AutomationElement item,Selection selection,string replacement)
    {
        try
        {
            if(!item.TryGetCurrentPattern(TextPattern.Pattern,out var pattern)||pattern is not TextPattern text) return null;
            var document=text.DocumentRange;
            var prefix=document.Clone();
            prefix.MoveEndpointByRange(TextPatternRangeEndpoint.End,selection.Range,TextPatternRangeEndpoint.Start);
            return Replacing(document.GetText(50001),prefix.GetText(50001).Length,selection.Text,replacement);
        }
        catch(Exception ex) when(ex is ElementNotAvailableException or InvalidOperationException or COMException) { return null; }
    }

    internal static string? Replacing(string before,int start,string selection,string replacement)
    {
        if(before.Length>50000 || start<0 || start>before.Length-selection.Length ||
           !before.AsSpan(start,selection.Length).SequenceEqual(selection.AsSpan())) return null;
        return before.Remove(start,selection.Length).Insert(start,replacement);
    }

    internal static bool ConfirmsReplacement(string expected,string? actual) =>
        actual is not null && string.Equals(expected.Normalize(),actual.Normalize(),StringComparison.Ordinal);

    public async Task<PasteResult> PasteAsync(string text, bool learn, CancellationToken cancellation, Selection? requiredSelection=null)
    {
        var current = Current();
        if (current is null) return new(PasteOutcome.FocusChanged);
        for (int i=0;i<15 && ModifiersHeld();i++) await Task.Delay(40,cancellation);
        if (ModifiersHeld()) return new(PasteOutcome.Denied);
        current = Current();
        if (current is null) return new(PasteOutcome.FocusChanged);
        string? before = requiredSelection is null?Snapshot(current):TextPatternSnapshot(current);
        string? expected=null;
        if(requiredSelection is not null)
        {
            if(!MatchesSelection(requiredSelection)) return new(PasteOutcome.FocusChanged);
            expected=ExpectedReplacement(current,requiredSelection,text);
            if(expected is null) return new(PasteOutcome.Denied);
        }
        // Do not touch the clipboard, even temporarily. Control characters can
        // trigger an app action, so leave multiline text for explicit Copy.
        if (text.Length > 4000 || text.Any(char.IsControl) || before is null)
            return new(PasteOutcome.Denied);
        cancellation.ThrowIfCancellationRequested();
        if (Current() is null || (requiredSelection is not null && !MatchesSelection(requiredSelection))) return new(PasteOutcome.FocusChanged);
        var keys = text.SelectMany(c => new[] { UnicodeKey(c,false), UnicodeKey(c,true) }).ToArray();
        if (SendInput((uint)keys.Length,keys,Marshal.SizeOf<INPUT>()) != keys.Length)
            return new(PasteOutcome.Unverified);
        for (int i=0;i<6;i++)
        {
            await Task.Delay(100,cancellation);
            current = Current();
            if (current is null) break;
            string? after = requiredSelection is null?Snapshot(current):TextPatternSnapshot(current);
            if (expected is not null?ConfirmsReplacement(expected,after):Confirm(before,after,text))
            {
                CorrectionScope? scope = learn && before != null && !before.Contains(text,StringComparison.Ordinal) && after != null
                    ? CorrectionScope.Make(after,text) : null;
                return new(PasteOutcome.Inserted,scope);
            }
        }
        // Do not automatically repeat a possibly successful paste.
        return new(PasteOutcome.Unverified);
    }

    public static bool Confirm(string? before, string? after, string value)
    {
        if (before is null || after is null || string.IsNullOrEmpty(value) || before==after) return false;
        static int Count(string text, string value) => text.Split(value,StringSplitOptions.None).Length-1;
        return Count(after.Normalize(),value.Normalize()) > Count(before.Normalize(),value.Normalize());
    }

    public string? ReadCorrection(CorrectionScope scope)
    {
        var current = Current();
        if (current is null) return null;
        var value = Snapshot(current);
        return value is null ? null : scope.Extract(value);
    }

    private static bool ModifiersHeld() => new[]{0x10,0x11,0x12,0x5B,0x5C}.Any(v => (GetAsyncKeyState(v)&0x8000)!=0);
    private static INPUT UnicodeKey(char code,bool keyUp) => new() { type=1, union=new InputUnion { keyboard=new KEYBDINPUT { wScan=code,dwFlags=keyUp?6u:4u } } };
    [StructLayout(LayoutKind.Sequential)] private struct INPUT { public uint type; public InputUnion union; }
    [StructLayout(LayoutKind.Explicit)] private struct InputUnion
    { [FieldOffset(0)] public KEYBDINPUT keyboard; [FieldOffset(0)] public MOUSEINPUT mouse; [FieldOffset(0)] public HARDWAREINPUT hardware; }
    [StructLayout(LayoutKind.Sequential)] private struct KEYBDINPUT
    { public ushort wVk,wScan; public uint dwFlags,time; public UIntPtr dwExtraInfo; }
    [StructLayout(LayoutKind.Sequential)] private struct MOUSEINPUT
    { public int dx,dy; public uint mouseData,dwFlags,time; public UIntPtr dwExtraInfo; }
    [StructLayout(LayoutKind.Sequential)] private struct HARDWAREINPUT
    { public uint uMsg; public ushort wParamL,wParamH; }
    [DllImport("user32.dll")] private static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr hwnd,out uint pid);
    [DllImport("user32.dll")] private static extern short GetAsyncKeyState(int key);
    [DllImport("user32.dll",SetLastError=true)] private static extern uint SendInput(uint count,INPUT[] inputs,int size);
}

/// Only the newly inserted fragment is retained. The surrounding text is hashed.
internal sealed record CorrectionScope(string Original,int PrefixLength,int SuffixLength,byte[] PrefixHash,byte[] SuffixHash)
{
    private static byte[] Hash(string value) => SHA256.HashData(Encoding.UTF8.GetBytes(value));
    public static CorrectionScope? Make(string field,string inserted)
    {
        field=field.Normalize(); inserted=inserted.Normalize();
        if (field.Length>50000 || inserted.Length is <2 or >4000) return null;
        int at=field.IndexOf(inserted,StringComparison.Ordinal);
        if (at<0 || field.IndexOf(inserted,at+inserted.Length,StringComparison.Ordinal)>=0) return null;
        string prefix=field[..at], suffix=field[(at+inserted.Length)..];
        return new(inserted,prefix.Length,suffix.Length,Hash(prefix),Hash(suffix));
    }
    public string? Extract(string field)
    {
        field=field.Normalize();
        if (field.Length>50000 || field.Length<PrefixLength+SuffixLength) return null;
        if (!Hash(field[..PrefixLength]).SequenceEqual(PrefixHash) || !Hash(field[(field.Length-SuffixLength)..]).SequenceEqual(SuffixHash)) return null;
        string fragment=field[PrefixLength..(field.Length-SuffixLength)];
        return fragment.Length<=4000?fragment:null;
    }
}
