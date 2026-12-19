using System.Runtime.InteropServices;
using System.Windows.Interop;

namespace EmojiPicker;

/// <summary>Registers the global Ctrl+Shift+E shortcut with <c>RegisterHotKey</c> on a message-only window.</summary>
public sealed partial class HotKey : IDisposable
{
    private const int Id = 0x454D;
    private const uint MOD_CONTROL = 0x2, MOD_SHIFT = 0x4, MOD_NOREPEAT = 0x4000;

    private readonly HwndSource _source;
    private readonly Action _onPress;
    private bool _registered;

    public HotKey(Action onPress)
    {
        _onPress = onPress;
        var parameters = new HwndSourceParameters("EmojiPickerHotKey") { ParentWindow = -3 /* HWND_MESSAGE */, Width = 0, Height = 0 };
        _source = new HwndSource(parameters);
        _source.AddHook(WndProc);
    }

    /// <summary>Registers the shortcut. Returns false when another app already owns it.</summary>
    public bool Register()
    {
        if (_registered) return true;
        _registered = RegisterHotKey(_source.Handle, Id, MOD_CONTROL | MOD_SHIFT | MOD_NOREPEAT, (uint)Native.VK_E);
        return _registered;
    }

    private nint WndProc(nint hwnd, int msg, nint wParam, nint lParam, ref bool handled)
    {
        if (msg == Native.WM_HOTKEY && wParam == Id)
        {
            handled = true;
            _onPress();
        }
        return 0;
    }

    public void Dispose()
    {
        if (_registered) UnregisterHotKey(_source.Handle, Id);
        _registered = false;
        _source.Dispose();
    }

    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool RegisterHotKey(nint hWnd, int id, uint fsModifiers, uint vk);

    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool UnregisterHotKey(nint hWnd, int id);
}
