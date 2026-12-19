using System.Runtime.InteropServices;
using System.Windows;
using static EmojiPicker.Native;

namespace EmojiPicker;

/// <summary>Posts synthetic keyboard input with <c>SendInput</c>.</summary>
public static class InputSender
{
    /// <summary>
    /// Stamped into <c>dwExtraInfo</c> of every event we send ("EMJP"), so our own hook can tell them apart from real
    /// typing and never feeds on its own Backspace / arrows / Unicode characters.
    /// </summary>
    public static readonly nint Tag = 0x454D4A50;

    private static bool IsExtended(int vk) => vk is VK_LEFT or VK_RIGHT or VK_UP or VK_DOWN or VK_HOME or VK_END
        or VK_PRIOR or VK_NEXT or VK_INSERT or VK_DELETE or VK_RCONTROL or VK_RMENU;

    private static INPUT Key(int vk, bool up) => new()
    {
        type = INPUT_KEYBOARD,
        U = new InputUnion
        {
            ki = new KEYBDINPUT
            {
                wVk = (ushort)vk,
                dwFlags = (up ? KEYEVENTF_KEYUP : 0) | (IsExtended(vk) ? KEYEVENTF_EXTENDEDKEY : 0),
                dwExtraInfo = Tag,
            },
        },
    };

    private static INPUT Unicode(char unit, bool up) => new()
    {
        type = INPUT_KEYBOARD,
        U = new InputUnion
        {
            ki = new KEYBDINPUT { wScan = unit, dwFlags = KEYEVENTF_UNICODE | (up ? KEYEVENTF_KEYUP : 0), dwExtraInfo = Tag },
        },
    };

    private static void Send(List<INPUT> inputs)
    {
        if (inputs.Count == 0) return;
        SendInput((uint)inputs.Count, inputs.ToArray(), Marshal.SizeOf<INPUT>());
    }

    /// <summary>Presses and releases <paramref name="vk"/> <paramref name="times"/> times, holding the given modifier keys.</summary>
    public static void Tap(int vk, int times = 1, params int[] modifiers)
    {
        if (times <= 0) return;
        var inputs = new List<INPUT>();
        foreach (var modifier in modifiers) inputs.Add(Key(modifier, up: false));
        for (var i = 0; i < times; i++)
        {
            inputs.Add(Key(vk, up: false));
            inputs.Add(Key(vk, up: true));
        }
        for (var i = modifiers.Length - 1; i >= 0; i--) inputs.Add(Key(modifiers[i], up: true));
        Send(inputs);
    }

    /// <summary>Types <paramref name="text"/> as Unicode key events: no clipboard, and it lands in practically every app.</summary>
    public static void Type(string text)
    {
        var inputs = new List<INPUT>(text.Length * 2);
        foreach (var unit in text)
        {
            inputs.Add(Unicode(unit, up: false));
            inputs.Add(Unicode(unit, up: true));
        }
        Send(inputs);
    }

    /// <summary>
    /// The hot key (Ctrl+Shift+E) or the Enter/Tab that picked an emoji may still be physically held when we start
    /// sending keys. Waiting for the modifiers to come up keeps them from leaking into our input.
    /// </summary>
    public static async Task WaitForModifierRelease(int timeoutMs = 450)
    {
        var deadline = Environment.TickCount64 + timeoutMs;
        while (Environment.TickCount64 < deadline
               && (IsDown(VK_SHIFT) || IsDown(VK_CONTROL) || IsDown(VK_MENU) || IsDown(VK_LWIN) || IsDown(VK_RWIN)))
        {
            await Task.Delay(15);
        }
    }
}

/// <summary>A copy of every clipboard format, so the clipboard can be put back after borrowing it for a copy.</summary>
public sealed class ClipboardSnapshot
{
    private readonly List<(string Format, object Data)> _items = new();

    private ClipboardSnapshot() { }

    /// <summary>Must run on an STA thread (the UI thread).</summary>
    public static ClipboardSnapshot Take()
    {
        var snapshot = new ClipboardSnapshot();
        try
        {
            if (Clipboard.GetDataObject() is { } data)
            {
                foreach (var format in data.GetFormats(autoConvert: false))
                {
                    try
                    {
                        if (data.GetData(format, autoConvert: false) is { } value) snapshot._items.Add((format, value));
                    }
                    catch
                    {
                        // Some formats (delay-rendered, private handles) cannot be copied; skip them.
                    }
                }
            }
        }
        catch
        {
        }
        return snapshot;
    }

    public void Restore()
    {
        for (var attempt = 0; attempt < 5; attempt++)
        {
            try
            {
                if (_items.Count == 0)
                {
                    Clipboard.Clear();
                    return;
                }
                var data = new DataObject();
                foreach (var (format, value) in _items) data.SetData(format, value);
                Clipboard.SetDataObject(data, copy: true);
                return;
            }
            catch (COMException)
            {
                Thread.Sleep(20); // the clipboard is briefly held by another app
            }
            catch
            {
                return;
            }
        }
    }

    /// <summary>Leaves <paramref name="text"/> on the clipboard for a manual Ctrl+V.</summary>
    public static void SetText(string text)
    {
        for (var attempt = 0; attempt < 5; attempt++)
        {
            try
            {
                Clipboard.SetText(text);
                return;
            }
            catch (COMException)
            {
                Thread.Sleep(20);
            }
        }
    }
}
