using System.Diagnostics;
using System.Runtime.InteropServices;
using static EmojiPicker.Native;

namespace EmojiPicker;

[Flags]
public enum KeyModifiers
{
    None = 0,
    Shift = 1,
    Control = 2,
    Alt = 4,
    Win = 8,
    /// <summary>Shortcuts: anything other than Shift (which just produces capitals and symbols).</summary>
    Shortcut = Control | Alt | Win,
}

/// <summary>A key press, decoded into plain values.</summary>
public sealed record KeyInput(int Vk, string Characters, KeyModifiers Modifiers, bool IsRepeat, bool IsDeadKey)
{
    public bool HasShortcutModifier => (Modifiers & KeyModifiers.Shortcut) != 0;

    /// <summary>A bare 1–9 (top row or keypad). Any modifier disqualifies it, so ! and Ctrl+1 still work.</summary>
    public int? QuickPickDigit =>
        Modifiers == KeyModifiers.None && Characters.Length == 1 && Characters[0] is >= '1' and <= '9'
            ? Characters[0] - '0'
            : null;
}

public abstract record HookEvent
{
    public sealed record Key(KeyInput Input) : HookEvent;
    /// <summary>A mouse button went down at this point (physical screen pixels).</summary>
    public sealed record MouseDown(int X, int Y) : HookEvent;
    /// <summary>The left button was released: the click has landed, so the caret is where the user put it.</summary>
    public sealed record MouseUp(int X, int Y) : HookEvent;
    /// <summary>The hook had died and was reinstalled; keystrokes may have been missed.</summary>
    public sealed record Interrupted : HookEvent;
}

/// <summary>
/// Watches typing system-wide through low-level keyboard and mouse hooks (the Windows counterpart of the macOS
/// CGEventTap). The hooks run on the UI thread, so the handler can look at app state directly, and returning
/// <c>true</c> from a key event swallows it before the app being typed in ever sees it: that is what lets 1–9 pick
/// an emoji instead of typing a digit. Our own injected input (tagged in <c>dwExtraInfo</c>) is never handled.
/// </summary>
public sealed class InputHook : IDisposable
{
    /// <summary>Return <c>true</c> from a key event to consume it. The return value is ignored for clicks.</summary>
    public Func<HookEvent, bool> Handler { get; set; } = _ => false;

    private readonly HookProc _keyboardProc;
    private readonly HookProc _mouseProc;
    private nint _keyboardHook;
    private nint _mouseHook;
    private readonly HashSet<int> _down = new();
    /// <summary>Keys whose key-down was swallowed: their key-up is swallowed too.</summary>
    private readonly HashSet<int> _swallowed = new();
    private bool _capsLock;
    private long _lastEventTick = Environment.TickCount64;

    public InputHook()
    {
        _keyboardProc = KeyboardProc;
        _mouseProc = MouseProc;
    }

    public bool IsActive => _keyboardHook != 0;

    public void Start()
    {
        if (_keyboardHook != 0) return;
        _capsLock = (GetKeyState(VK_CAPITAL) & 1) != 0;
        var module = GetModuleHandleW(null);
        _keyboardHook = SetWindowsHookExW(WH_KEYBOARD_LL, _keyboardProc, module, 0);
        _mouseHook = SetWindowsHookExW(WH_MOUSE_LL, _mouseProc, module, 0);
        _lastEventTick = Environment.TickCount64;
        if (_keyboardHook == 0) Debug.WriteLine($"EmojiPicker: keyboard hook failed ({Marshal.GetLastWin32Error()})");
    }

    public void Stop()
    {
        if (_keyboardHook != 0) UnhookWindowsHookEx(_keyboardHook);
        if (_mouseHook != 0) UnhookWindowsHookEx(_mouseHook);
        _keyboardHook = _mouseHook = 0;
        _down.Clear();
        _swallowed.Clear();
    }

    /// <summary>
    /// Windows silently removes a low-level hook whose callback once took too long. Call periodically: when the
    /// system saw input we never did, the hooks are reinstalled and the handler is told keystrokes were missed.
    /// </summary>
    public void Revive()
    {
        var info = new LASTINPUTINFO { cbSize = (uint)Marshal.SizeOf<LASTINPUTINFO>() };
        if (!GetLastInputInfo(ref info)) return;
        // GetLastInputInfo is a 32-bit tick count; compare in that domain.
        var lastInput = (uint)info.dwTime;
        var lastSeen = (uint)_lastEventTick;
        if (unchecked((int)(lastInput - lastSeen)) < 2000) return;
        Debug.WriteLine("EmojiPicker: input hook went silent; reinstalling");
        Stop();
        Start();
        Handler(new HookEvent.Interrupted());
    }

    public void Dispose() => Stop();

    // MARK: Callbacks

    private nint KeyboardProc(int nCode, nint wParam, nint lParam)
    {
        if (nCode < 0) return CallNextHookEx(_keyboardHook, nCode, wParam, lParam);
        _lastEventTick = Environment.TickCount64;
        try
        {
            var data = Marshal.PtrToStructure<KBDLLHOOKSTRUCT>(lParam);
            if (data.dwExtraInfo == InputSender.Tag) return CallNextHookEx(_keyboardHook, nCode, wParam, lParam);

            var vk = (int)data.vkCode;
            var message = (int)wParam;
            if (message is WM_KEYUP or WM_SYSKEYUP)
            {
                _down.Remove(vk);
                if (_swallowed.Remove(vk)) return 1;
                return CallNextHookEx(_keyboardHook, nCode, wParam, lParam);
            }

            var isRepeat = !_down.Add(vk);
            if (vk == VK_CAPITAL && !isRepeat) _capsLock = !_capsLock;
            if (IsModifierKey(vk)) return CallNextHookEx(_keyboardHook, nCode, wParam, lParam);

            var input = Decode(data, isRepeat);
            if (Handler(new HookEvent.Key(input)))
            {
                _swallowed.Add(vk);
                return 1;
            }
        }
        catch (Exception ex)
        {
            Debug.WriteLine($"EmojiPicker: keyboard hook error: {ex}");
        }
        return CallNextHookEx(_keyboardHook, nCode, wParam, lParam);
    }

    private nint MouseProc(int nCode, nint wParam, nint lParam)
    {
        if (nCode < 0) return CallNextHookEx(_mouseHook, nCode, wParam, lParam);
        _lastEventTick = Environment.TickCount64;
        try
        {
            var message = (int)wParam;
            if (message is WM_LBUTTONDOWN or WM_RBUTTONDOWN or WM_MBUTTONDOWN or WM_XBUTTONDOWN or WM_LBUTTONUP)
            {
                var data = Marshal.PtrToStructure<MSLLHOOKSTRUCT>(lParam);
                if (data.dwExtraInfo != InputSender.Tag)
                {
                    HookEvent e = message == WM_LBUTTONUP
                        ? new HookEvent.MouseUp(data.pt.X, data.pt.Y)
                        : new HookEvent.MouseDown(data.pt.X, data.pt.Y);
                    Handler(e);
                }
            }
        }
        catch (Exception ex)
        {
            Debug.WriteLine($"EmojiPicker: mouse hook error: {ex}");
        }
        return CallNextHookEx(_mouseHook, nCode, wParam, lParam);
    }

    // MARK: Decoding

    private static bool IsModifierKey(int vk) => vk is VK_SHIFT or VK_CONTROL or VK_MENU or VK_LSHIFT or VK_RSHIFT
        or VK_LCONTROL or VK_RCONTROL or VK_LMENU or VK_RMENU or VK_LWIN or VK_RWIN or VK_CAPITAL or VK_NUMLOCK or VK_SCROLL;

    private KeyInput Decode(KBDLLHOOKSTRUCT data, bool isRepeat)
    {
        var shift = IsDown(VK_SHIFT);
        var control = IsDown(VK_CONTROL);
        var alt = IsDown(VK_MENU);
        var win = IsDown(VK_LWIN) || IsDown(VK_RWIN);

        var state = new byte[256];
        if (shift) state[VK_SHIFT] = state[VK_LSHIFT] = 0x80;
        if (control) state[VK_CONTROL] = state[VK_LCONTROL] = 0x80;
        if (alt) state[VK_MENU] = 0x80;
        if (IsDown(VK_RMENU)) state[VK_RMENU] = 0x80;
        if (IsDown(VK_LMENU)) state[VK_LMENU] = 0x80;
        if (_capsLock) state[VK_CAPITAL] = 0x01;

        var layout = GetKeyboardLayout(ForegroundThreadId());
        var buffer = new char[8];
        // Flag 0x4: don't change the keyboard state, so dead keys keep working in the app being typed in.
        var count = ToUnicodeEx(data.vkCode, data.scanCode, state, buffer, buffer.Length, 0x4, layout);
        var isDead = count < 0;
        var characters = count > 0 ? new string(buffer, 0, count) : "";

        var modifiers = KeyModifiers.None;
        if (shift) modifiers |= KeyModifiers.Shift;
        if (win) modifiers |= KeyModifiers.Win;
        // AltGr (reported as Ctrl+Alt) that produces a character is typing, not a shortcut (Polish ą, German @).
        var isAltGrText = control && alt && characters.Length > 0 && !char.IsControl(characters[0]);
        if (!isAltGrText)
        {
            if (control) modifiers |= KeyModifiers.Control;
            if (alt) modifiers |= KeyModifiers.Alt;
        }
        return new KeyInput((int)data.vkCode, characters, modifiers, isRepeat, isDead);
    }

    private static uint ForegroundThreadId() => GetWindowThreadProcessId(GetForegroundWindow(), out _);

    [StructLayout(LayoutKind.Sequential)]
    private struct LASTINPUTINFO
    {
        public uint cbSize;
        public uint dwTime;
    }

    [DllImport("user32.dll")]
    private static extern bool GetLastInputInfo(ref LASTINPUTINFO plii);
}
