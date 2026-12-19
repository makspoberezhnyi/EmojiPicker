using System.Diagnostics;
using System.Windows.Automation;
using System.Windows.Automation.Text;
using static EmojiPicker.Native;

namespace EmojiPicker;

/// <summary>A rectangle in physical screen pixels (the coordinates Win32, UI Automation and the hooks use).</summary>
public readonly record struct ScreenRect(double X, double Y, double Width, double Height)
{
    public double Right => X + Width;
    public double Bottom => Y + Height;
    public bool IsUsable => Height > 0 && double.IsFinite(X) && double.IsFinite(Y) && !(X == 0 && Y == 0 && Width == 0);
    public bool Contains(double x, double y) => x >= X && x <= Right && y >= Y && y <= Bottom;

    public static ScreenRect FromRect(System.Windows.Rect r) => new(r.X, r.Y, r.Width, r.Height);

    /// <summary>A thin rectangle around the mouse pointer: the anchor of last resort.</summary>
    public static ScreenRect AroundMouse()
    {
        GetCursorPos(out var p);
        return new ScreenRect(p.X, p.Y - 10, 1, 20);
    }
}

/// <summary>The window that has the keyboard focus right now.</summary>
public readonly record struct ForegroundInfo(nint Hwnd, uint ProcessId, uint ThreadId)
{
    public bool IsOwnProcess => ProcessId == (uint)Environment.ProcessId;

    public static ForegroundInfo Current()
    {
        var hwnd = GetForegroundWindow();
        var thread = GetWindowThreadProcessId(hwnd, out var pid);
        return new ForegroundInfo(hwnd, pid, thread);
    }
}

/// <summary>What UI Automation reports about the focused element of another app.</summary>
public sealed class FieldInfo
{
    public bool IsPassword { get; init; }
    /// <summary>The caret sits in text that can be typed into (not a read-only document or page).</summary>
    public bool IsEditable { get; init; }
    /// <summary>Text around the caret (a window of it, not the whole document); null when the field hides its text.</summary>
    public string? Text { get; init; }
    /// <summary>The caret's UTF-16 offset inside <see cref="Text"/>.</summary>
    public int Caret { get; init; }
    public bool HasSelection { get; init; }
    public ScreenRect? CaretRect { get; init; }
    public ScreenRect? ElementRect { get; init; }
    internal TextPatternRange? CaretRange { get; init; }
}

/// <summary>
/// Reads the focused field of other apps without touching their text, selection or the clipboard: the system caret
/// through <c>GetGUIThreadInfo</c>, and the text around the caret through UI Automation's TextPattern. UI Automation
/// calls go to the target process and can be slow, so they run off the UI thread with a timeout.
/// </summary>
public static class FocusReader
{
    /// <summary>Characters read on each side of the caret: plenty for a word or two-word phrase.</summary>
    private const int TextWindow = 600;
    private static readonly SemaphoreSlim Gate = new(1, 1);

    /// <summary>The system caret of the foreground thread, when the app maintains one (Win32, WinForms, many others).</summary>
    public static ScreenRect? SystemCaretRect(ForegroundInfo foreground)
    {
        var info = new GUITHREADINFO { cbSize = System.Runtime.InteropServices.Marshal.SizeOf<GUITHREADINFO>() };
        if (!GetGUIThreadInfo(foreground.ThreadId, ref info) || info.hwndCaret == 0) return null;
        var rc = info.rcCaret;
        if (rc.Bottom - rc.Top <= 0) return null;
        var origin = new POINT { X = rc.Left, Y = rc.Top };
        if (!ClientToScreen(info.hwndCaret, ref origin)) return null;
        var rect = new ScreenRect(origin.X, origin.Y, Math.Max(1, rc.Right - rc.Left), rc.Bottom - rc.Top);
        return rect.IsUsable && OnSomeScreen(rect) ? rect : null;
    }

    /// <summary>A classic Win32 edit control with <c>ES_PASSWORD</c> (cheap, synchronous check).</summary>
    public static bool IsWin32PasswordField(ForegroundInfo foreground)
    {
        var info = new GUITHREADINFO { cbSize = System.Runtime.InteropServices.Marshal.SizeOf<GUITHREADINFO>() };
        if (!GetGUIThreadInfo(foreground.ThreadId, ref info) || info.hwndFocus == 0) return false;
        var className = GetClassName(info.hwndFocus);
        if (!className.Contains("Edit", StringComparison.OrdinalIgnoreCase)) return false;
        return (GetWindowLongPtr(info.hwndFocus, GWL_STYLE) & (nint)ES_PASSWORD) != 0;
    }

    /// <summary>
    /// Inspects the focused element of another app through UI Automation. Returns null when nothing usable is
    /// focused, the app does not answer within <paramref name="timeoutMs"/>, or it is our own process.
    /// </summary>
    public static async Task<FieldInfo?> InspectAsync(bool readText, int timeoutMs = 350, CancellationToken token = default)
    {
        if (!await Gate.WaitAsync(0, token).ConfigureAwait(false))
        {
            // A previous call is still waiting on a slow app: don't pile up more.
            return null;
        }
        var work = Task.Run(() =>
        {
            try { return Inspect(readText); }
            catch (Exception ex)
            {
                Debug.WriteLine($"EmojiPicker: UI Automation failed: {ex.Message}");
                return null;
            }
            finally { Gate.Release(); }
        }, CancellationToken.None);
        var finished = await Task.WhenAny(work, Task.Delay(timeoutMs, token)).ConfigureAwait(false);
        return finished == work ? await work.ConfigureAwait(false) : null;
    }

    private static FieldInfo? Inspect(bool readText)
    {
        var element = AutomationElement.FocusedElement;
        if (element is null) return null;
        var current = element.Current;
        if (current.ProcessId == Environment.ProcessId) return null;

        ScreenRect? elementRect = null;
        var bounds = current.BoundingRectangle;
        if (!bounds.IsEmpty && bounds.Height > 0) elementRect = ScreenRect.FromRect(bounds);

        if (current.IsPassword) return new FieldInfo { IsPassword = true, ElementRect = elementRect };

        if (!element.TryGetCurrentPattern(TextPattern.Pattern, out var patternObject) || patternObject is not TextPattern text)
        {
            var editable = current.ControlType == ControlType.Edit
                && (!element.TryGetCurrentPattern(ValuePattern.Pattern, out var vp) || !((ValuePattern)vp).Current.IsReadOnly);
            return new FieldInfo { IsEditable = editable, ElementRect = elementRect };
        }

        var selection = text.GetSelection();
        if (selection.Length == 0)
            return new FieldInfo { IsEditable = current.ControlType == ControlType.Edit, ElementRect = elementRect };

        var caret = selection[0];
        var hasSelection = selection.Length > 1
            || caret.CompareEndpoints(TextPatternRangeEndpoint.Start, caret, TextPatternRangeEndpoint.End) != 0;
        var isEditable = IsEditable(element, current, caret);

        // The caret is the end of the selection; work with a degenerate range there.
        var caretRange = caret.Clone();
        caretRange.MoveEndpointByRange(TextPatternRangeEndpoint.Start, caretRange, TextPatternRangeEndpoint.End);

        var caretRect = RectOf(caretRange) ?? RectOfPreviousCharacter(caretRange);

        string? windowText = null;
        var caretOffset = 0;
        if (readText && !hasSelection)
        {
            var before = caretRange.Clone();
            before.MoveEndpointByUnit(TextPatternRangeEndpoint.Start, TextUnit.Character, -TextWindow);
            var after = caretRange.Clone();
            after.MoveEndpointByUnit(TextPatternRangeEndpoint.End, TextUnit.Character, TextWindow);
            var beforeText = before.GetText(-1) ?? "";
            var afterText = after.GetText(-1) ?? "";
            windowText = beforeText + afterText;
            caretOffset = beforeText.Length;
        }

        return new FieldInfo
        {
            IsEditable = isEditable,
            Text = windowText,
            Caret = caretOffset,
            HasSelection = hasSelection,
            CaretRect = caretRect,
            ElementRect = elementRect,
            CaretRange = caretRange,
        };
    }

    private static bool IsEditable(AutomationElement element, AutomationElement.AutomationElementInformation current, TextPatternRange caret)
    {
        try
        {
            var readOnly = caret.GetAttributeValue(TextPattern.IsReadOnlyAttribute);
            if (readOnly is bool flag) return !flag;
        }
        catch
        {
        }
        if (element.TryGetCurrentPattern(ValuePattern.Pattern, out var vp)) return !((ValuePattern)vp).Current.IsReadOnly;
        return current.ControlType == ControlType.Edit;
    }

    /// <summary>Screen rectangle of the text from <paramref name="startDelta"/> to <paramref name="endDelta"/> characters around the caret.</summary>
    public static Task<ScreenRect?> RangeRectAsync(FieldInfo field, int startDelta, int endDelta, int timeoutMs = 250)
    {
        if (field.CaretRange is not { } caret) return Task.FromResult<ScreenRect?>(null);
        var work = Task.Run(() =>
        {
            try
            {
                var range = caret.Clone();
                if (endDelta != 0) range.MoveEndpointByUnit(TextPatternRangeEndpoint.End, TextUnit.Character, endDelta);
                if (startDelta != 0) range.MoveEndpointByUnit(TextPatternRangeEndpoint.Start, TextUnit.Character, startDelta);
                return RectOf(range);
            }
            catch
            {
                return null;
            }
        });
        return Task.WhenAny(work, Task.Delay(timeoutMs)).ContinueWith(t => t.Result == work ? work.Result : null);
    }

    private static ScreenRect? RectOf(TextPatternRange range)
    {
        var rects = range.GetBoundingRectangles();
        if (rects is null || rects.Length == 0) return null;
        // A word may wrap; anchor to its last line, where the caret is.
        var rect = ScreenRect.FromRect(rects[^1]);
        if (rects.Length > 1)
        {
            var first = rects[0];
            if (Math.Abs(first.Y - rects[^1].Y) < 1) rect = ScreenRect.FromRect(System.Windows.Rect.Union(first, rects[^1]));
        }
        return rect.IsUsable && OnSomeScreen(rect) ? rect : null;
    }

    private static ScreenRect? RectOfPreviousCharacter(TextPatternRange caret)
    {
        var range = caret.Clone();
        if (range.MoveEndpointByUnit(TextPatternRangeEndpoint.Start, TextUnit.Character, -1) == 0) return null;
        if (RectOf(range) is not { } previous) return null;
        return new ScreenRect(previous.Right, previous.Y, 1, previous.Height);
    }

    public static bool OnSomeScreen(ScreenRect rect)
    {
        var center = new POINT { X = (int)(rect.X + rect.Width / 2), Y = (int)(rect.Y + rect.Height / 2) };
        var monitor = MonitorFromPoint(center, MONITOR_DEFAULTTONEAREST);
        var info = new MONITORINFO { cbSize = System.Runtime.InteropServices.Marshal.SizeOf<MONITORINFO>() };
        if (!GetMonitorInfo(monitor, ref info)) return true;
        var m = info.rcMonitor;
        return center.X >= m.Left && center.X < m.Right && center.Y >= m.Top && center.Y < m.Bottom;
    }
}
