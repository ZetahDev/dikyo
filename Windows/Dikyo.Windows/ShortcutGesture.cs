namespace Dikyo.Windows;

internal enum ShortcutBehavior { Toggle, Hold }
internal enum ShortcutAction { None, Toggle, Begin, End, Cancel }

/// <summary>Tracks the explicitly registered hotkey, not unrestricted keyboard events.</summary>
internal sealed class ShortcutGesture
{
    public bool Pressed { get; private set; }
    private bool owner;

    public ShortcutAction Press(ShortcutBehavior behavior, bool canBegin, bool keyDown)
    {
        if (Pressed) return ShortcutAction.None;
        Pressed = true;
        if (behavior == ShortcutBehavior.Toggle)
            return owner ? ShortcutAction.None : ShortcutAction.Toggle;
        if (!canBegin || !keyDown || owner) return ShortcutAction.None;
        owner = true;
        return ShortcutAction.Begin;
    }

    // Only the primary key matters: releasing any modifier alone is not a finish.
    public ShortcutAction Release(bool keyDown)
    {
        if (keyDown || !Pressed) return ShortcutAction.None;
        Pressed = false;
        if (!owner) return ShortcutAction.None;
        owner = false;
        return ShortcutAction.End;
    }

    // Stop/cancel/timeout may happen before key-up. Keep suppressing repeats.
    public void SessionEnded() => owner = false;
    public ShortcutAction CancelHold()
    {
        if (!owner) return ShortcutAction.None;
        owner = false;
        return ShortcutAction.Cancel;
    }
    public void SuppressPress() => Pressed = true;
    public ShortcutAction Reset()
    {
        var action = CancelHold();
        Pressed = false;
        return action;
    }
}
