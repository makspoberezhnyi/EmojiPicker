using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Effects;
using System.Windows.Shapes;
using EmojiPicker.Core;
using static EmojiPicker.Native;

namespace EmojiPicker;

// MARK: - Model

/// <summary>State of the bar: what was typed, what matches, what is selected. A port of the macOS SuggestionBarModel.</summary>
public sealed class SuggestionBarModel
{
    public const int MaxResults = 9;

    private readonly EmojiMatcher _matcher;
    private readonly UsageStore _usage;
    private readonly Func<SkinTone> _skinTone;
    private readonly Dictionary<string, EmojiEntry> _byEmoji = new();

    public string Query { get; private set; } = "";
    public List<EmojiMatch> Matches { get; private set; } = [];
    public bool ShowingRecents { get; private set; }
    public int SelectedIndex { get; private set; }
    public int? HoveredIndex { get; private set; }
    /// <summary><c>true</c> while the user refines the search by typing into the bar.</summary>
    public bool IsEditing { get; private set; }
    /// <summary><c>true</c> for the automatic as-you-type bar.</summary>
    public bool IsPassive { get; private set; }
    public InsertAction DefaultAction { get; set; } = InsertAction.Replace;
    /// <summary>Replaces the tiles for a moment (e.g. "Copied").</summary>
    public string? Notice { get; private set; }

    /// <summary>Anything visible changed.</summary>
    public event Action? Changed;
    public event Action<EmojiEntry, InsertAction>? Committed;

    public SuggestionBarModel(EmojiMatcher matcher, UsageStore usage, Func<SkinTone> skinTone)
    {
        _matcher = matcher;
        _usage = usage;
        _skinTone = skinTone;
        // Recents are stored exactly as picked, so a toned pick (👍🏾) must map back to its entry.
        foreach (var entry in matcher.Entries)
        {
            _byEmoji.TryAdd(entry.Emoji, entry);
            foreach (var tone in SkinToneExtensions.All.Where(t => t != SkinTone.None))
                _byEmoji.TryAdd(entry.Applying(tone).Emoji, entry.Applying(tone));
        }
    }

    public int? ActiveIndex
    {
        get
        {
            var index = HoveredIndex ?? SelectedIndex;
            return index >= 0 && index < Matches.Count ? index : null;
        }
    }

    public void Begin(string word)
    {
        Notice = null;
        HoveredIndex = null;
        IsPassive = false;
        Query = word;
        IsEditing = word.Length == 0;
        Reload();
    }

    public void BeginLive(string word, List<EmojiMatch> matches)
    {
        Notice = null;
        HoveredIndex = null;
        IsPassive = true;
        IsEditing = false;
        ShowingRecents = false;
        Query = word;
        Matches = matches;
        SelectedIndex = 0;
        Changed?.Invoke();
    }

    public void UpdateLive(string word, List<EmojiMatch> matches)
    {
        if (word == Query && matches.Select(m => m.Entry.Emoji).SequenceEqual(Matches.Select(m => m.Entry.Emoji))) return;
        Query = word;
        Matches = matches;
        SelectedIndex = 0;
        HoveredIndex = null;
        Changed?.Invoke();
    }

    public void SetQuery(string text)
    {
        if (text == Query) return;
        Query = text;
        Reload();
    }

    /// <summary>Switches to the editable search, optionally appending the key that started the edit.</summary>
    public void BeginEditing(string appending = "")
    {
        IsEditing = true;
        Notice = null;
        if (appending.Length > 0) Query += appending;
        Reload();
    }

    public void SetNotice(string? notice)
    {
        Notice = notice;
        Changed?.Invoke();
    }

    public void SetHovered(int? index)
    {
        if (HoveredIndex == index) return;
        HoveredIndex = index;
        Changed?.Invoke();
    }

    private void Reload()
    {
        var trimmed = Query.Trim();
        if (trimmed.Length == 0)
        {
            Matches = _usage.RecentEmojis(MaxResults)
                .Select(e => _byEmoji.GetValueOrDefault(e))
                .OfType<EmojiEntry>()
                .Select(e => new EmojiMatch(e, 0))
                .ToList();
            ShowingRecents = Matches.Count > 0;
        }
        else
        {
            Matches = _matcher.Match(trimmed, _usage.Snapshot(), MaxResults, skinTone: _skinTone());
            ShowingRecents = false;
        }
        SelectedIndex = 0;
        HoveredIndex = null;
        Changed?.Invoke();
    }

    public void MoveSelection(int delta)
    {
        if (Matches.Count == 0) return;
        SelectedIndex = ((SelectedIndex + delta) % Matches.Count + Matches.Count) % Matches.Count;
        HoveredIndex = null;
        Changed?.Invoke();
    }

    /// <summary>Commits the highlighted emoji. <paramref name="opposite"/> flips the Enter default (Shift+Enter, Tab).</summary>
    public void CommitSelected(bool opposite)
    {
        if (SelectedIndex < 0 || SelectedIndex >= Matches.Count) return;
        Committed?.Invoke(Matches[SelectedIndex].Entry, opposite ? DefaultAction.Opposite() : DefaultAction);
    }

    /// <summary>Quick pick by position (the 1–9 badges).</summary>
    public void Commit(int index, bool opposite = false)
    {
        if (index < 0 || index >= Matches.Count) return;
        SelectedIndex = index;
        CommitSelected(opposite);
    }
}

// MARK: - Panel

/// <summary>
/// The floating emoji bar: a borderless, topmost window that never activates, so the app you are typing in keeps
/// the keyboard focus. Its keys (1–9, Esc, arrows, Enter, Tab, search letters) arrive through the input hook.
/// </summary>
public sealed class SuggestionPanel : Window
{
    public enum PresentationMode { Passive, Interactive }

    private const double TileWidth = 36, TileHeight = 40, TileSpacing = 2, Inset = 5, SearchRowHeight = 28, Radius = 8;
    private const double ShadowMargin = 12, EmojiSize = 24;

    public SuggestionBarModel Model { get; }
    public PresentationMode Mode { get; private set; } = PresentationMode.Interactive;
    public event Action? Dismissed;

    private readonly Border _card;
    private readonly StackPanel _content;
    private ScreenRect _anchor;
    private bool _dismissing;
    private int _generation;
    private readonly System.Windows.Threading.DispatcherTimer _caretBlink;
    private Rectangle? _caret;

    /// <summary>Visible and not on its way out.</summary>
    public bool IsShowing => IsVisible && !_dismissing;

    public SuggestionPanel(SuggestionBarModel model)
    {
        Model = model;
        WindowStyle = WindowStyle.None;
        AllowsTransparency = true;
        Background = Brushes.Transparent;
        ResizeMode = ResizeMode.NoResize;
        ShowInTaskbar = false;
        ShowActivated = false;
        Topmost = true;
        Focusable = false;
        SizeToContent = SizeToContent.WidthAndHeight;
        Title = "Emoji suggestions";
        UseLayoutRounding = true;

        _content = new StackPanel { Margin = new Thickness(Inset) };
        _card = new Border
        {
            CornerRadius = new CornerRadius(Radius),
            BorderThickness = new Thickness(1),
            Margin = new Thickness(ShadowMargin),
            Child = _content,
            Effect = new DropShadowEffect { BlurRadius = 18, ShadowDepth = 3, Direction = 270, Opacity = 0.28, Color = Colors.Black },
            RenderTransform = new TranslateTransform(),
        };
        Content = _card;
        RenderOptions.SetBitmapScalingMode(this, BitmapScalingMode.HighQuality);
        AutomationProperties_SetName(_card, "Emoji suggestions");

        _caretBlink = new System.Windows.Threading.DispatcherTimer { Interval = TimeSpan.FromMilliseconds(530) };
        _caretBlink.Tick += (_, _) =>
        {
            if (_caret is not null) _caret.Opacity = _caret.Opacity > 0 ? 0 : 1;
        };

        model.Changed += () =>
        {
            if (IsVisible) Render();
        };
        model.Committed += (_, _) => { };
        DpiChanged += (_, e) =>
        {
            // Re-render only after the DPI change has settled: replacing the content inside this event leaves the
            // layered window blank.
            var changed = Math.Abs(_renderScale - e.NewDpi.DpiScaleX) > 0.01;
            _renderScale = e.NewDpi.DpiScaleX;
            Dispatcher.BeginInvoke(() =>
            {
                if (changed && IsVisible) Render();
                Reposition();
            });
        };
        SizeChanged += (_, _) => Reposition();
    }

    private static void AutomationProperties_SetName(DependencyObject element, string name) =>
        System.Windows.Automation.AutomationProperties.SetName(element, name);

    protected override void OnSourceInitialized(EventArgs e)
    {
        base.OnSourceInitialized(e);
        var hwnd = new WindowInteropHelper(this).Handle;
        var style = GetWindowLongPtr(hwnd, GWL_EXSTYLE);
        SetWindowLongPtr(hwnd, GWL_EXSTYLE, style | (nint)(WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW | WS_EX_TOPMOST));
    }

    // MARK: Showing

    /// <summary>Shows the explicit (Ctrl+Shift+E) bar anchored to <paramref name="anchor"/> (physical screen pixels).</summary>
    public void Present(string word, ScreenRect anchor, InsertAction defaultAction)
    {
        Mode = PresentationMode.Interactive;
        Model.DefaultAction = defaultAction;
        Model.Begin(word);
        Show(anchor);
    }

    /// <summary>Shows the automatic as-you-type bar.</summary>
    public void PresentPassive(string word, List<EmojiMatch> matches, ScreenRect anchor, InsertAction defaultAction)
    {
        Mode = PresentationMode.Passive;
        Model.DefaultAction = defaultAction;
        Model.BeginLive(word, matches);
        Show(anchor);
    }

    /// <summary>Updates the automatic bar in place while the user keeps typing.</summary>
    public void UpdatePassive(string word, List<EmojiMatch> matches)
    {
        if (!IsShowing || Mode != PresentationMode.Passive) return;
        Model.UpdateLive(word, matches);
    }

    private void Show(ScreenRect anchor)
    {
        _generation++;
        _dismissing = false;
        _anchor = anchor;
        _renderScale = MonitorScale(anchor);
        ApplyTheme();
        Render();
        BeginAnimation(OpacityProperty, null);
        Opacity = 0;
        if (!IsVisible) Show();
        UpdateLayout();
        Reposition();
        Fade(1, 130);
        var shift = (TranslateTransform)_card.RenderTransform;
        shift.BeginAnimation(TranslateTransform.YProperty, SystemParameters.ClientAreaAnimation
            ? new DoubleAnimation(-3, 0, TimeSpan.FromMilliseconds(140)) { EasingFunction = new QuadraticEase { EasingMode = EasingMode.EaseOut } }
            : null);
    }

    /// <summary>Hides the bar with a short fade. Safe to call repeatedly.</summary>
    public void Dismiss()
    {
        if (!IsVisible || _dismissing) return;
        _dismissing = true;
        _caretBlink.Stop();
        var generation = _generation;
        Fade(0, 80, () =>
        {
            if (generation != _generation) return;
            Hide();
            _dismissing = false;
            Dismissed?.Invoke();
        });
    }

    /// <summary>Shows <paramref name="message"/> in place of the tiles, then closes the bar.</summary>
    public async void FlashNotice(string message, int closeAfterMs = 1300)
    {
        Model.SetNotice(message);
        var generation = _generation;
        await Task.Delay(closeAfterMs);
        if (generation == _generation) Dismiss();
    }

    /// <summary>Whether a point (physical screen pixels) lies on the bar.</summary>
    public bool ContainsScreenPoint(int x, int y)
    {
        if (!IsShowing) return false;
        var hwnd = new WindowInteropHelper(this).Handle;
        if (!GetWindowRect(hwnd, out var r)) return false;
        var margin = (ShadowMargin - 4) * Scale;
        return x >= r.Left + margin && x <= r.Right - margin && y >= r.Top + margin && y <= r.Bottom - margin;
    }

    private void Fade(double to, int ms, Action? completed = null)
    {
        var animation = new DoubleAnimation(to, TimeSpan.FromMilliseconds(ms)) { EasingFunction = new QuadraticEase { EasingMode = EasingMode.EaseOut } };
        if (completed is not null) animation.Completed += (_, _) => completed();
        BeginAnimation(OpacityProperty, animation);
    }

    // MARK: Geometry

    private double Scale => VisualTreeHelper.GetDpi(this).DpiScaleX;

    /// <summary>Scale of the monitor the bar is about to appear on: known before the window has a handle there, so emoji are rendered sharp on first show.</summary>
    private double _renderScale = 1;

    private static double MonitorScale(ScreenRect anchor)
    {
        var center = new POINT { X = (int)(anchor.X + anchor.Width / 2), Y = (int)(anchor.Y + anchor.Height / 2) };
        GetDpiForMonitor(MonitorFromPoint(center, MONITOR_DEFAULTTONEAREST), 0, out var dpi, out _);
        return dpi > 0 ? dpi / 96.0 : 1;
    }

    /// <summary>Prefers sitting just below the anchor; flips above it near the bottom of the screen.</summary>
    private void Reposition()
    {
        if (!IsVisible) return;
        var hwnd = new WindowInteropHelper(this).Handle;
        if (hwnd == 0) return;

        var center = new POINT { X = (int)(_anchor.X + _anchor.Width / 2), Y = (int)(_anchor.Y + _anchor.Height / 2) };
        var monitor = MonitorFromPoint(center, MONITOR_DEFAULTTONEAREST);
        var info = new MONITORINFO { cbSize = System.Runtime.InteropServices.Marshal.SizeOf<MONITORINFO>() };
        GetMonitorInfo(monitor, ref info);
        var work = info.rcWork;
        GetDpiForMonitor(monitor, 0, out var dpi, out _);
        var scale = dpi > 0 ? dpi / 96.0 : Scale;

        var margin = ShadowMargin * scale;
        var width = ActualWidth * scale;
        var height = ActualHeight * scale;
        var visibleHeight = height - 2 * margin;
        var gap = 6 * scale;

        var x = _anchor.X - 6 * scale - margin;
        var y = _anchor.Bottom + gap - margin;
        if (y + margin + visibleHeight > work.Bottom - 4 * scale) y = _anchor.Y - gap - visibleHeight - margin;
        x = Math.Min(Math.Max(x, work.Left + 8 * scale - margin), Math.Max(work.Left + 8 * scale - margin, work.Right - width + margin - 8 * scale));
        y = Math.Min(Math.Max(y, work.Top + 4 * scale - margin), Math.Max(work.Top + 4 * scale - margin, work.Bottom - height + margin - 4 * scale));

        SetWindowPos(hwnd, HWND_TOPMOST, (int)Math.Round(x), (int)Math.Round(y), 0, 0, SWP_NOSIZE | SWP_NOACTIVATE);
    }

    // MARK: Rendering

    private Brush _primary = Brushes.Black, _secondary = Brushes.Gray, _tertiary = Brushes.Gray, _hover = Brushes.Transparent,
        _selection = Brushes.Transparent, _accent = Brushes.Blue, _subtle = Brushes.Transparent;

    private void ApplyTheme()
    {
        _card.Background = Theme.BarBackground;
        _card.BorderBrush = Theme.BarBorder;
        _primary = Theme.PrimaryText;
        _secondary = Theme.SecondaryText;
        _tertiary = Theme.TertiaryText;
        _hover = Theme.Hover;
        _selection = Theme.Selection;
        _accent = Theme.AccentBrush;
        _subtle = Theme.Subtle;
    }

    private void Render()
    {
        _content.Children.Clear();
        _caret = null;
        _caretBlink.Stop();
        if (Model.IsEditing) _content.Children.Add(SearchRow());
        _content.Children.Add(TileRow());
    }

    private FrameworkElement TileRow()
    {
        var model = Model;
        if (model.Notice is { } notice)
            return CenteredText("✓  " + notice, _secondary, 230);
        if (model.Matches.Count == 0)
            return CenteredText(model.Query.Trim().Length == 0 ? "Type to find an emoji" : $"No emoji for “{model.Query}”", _secondary, 200);

        var row = new StackPanel { Orientation = Orientation.Horizontal, Height = TileHeight };
        var pixels = (int)Math.Ceiling(EmojiSize * _renderScale);
        for (var i = 0; i < model.Matches.Count; i++)
        {
            var index = i;
            var entry = model.Matches[i].Entry;
            var isSelected = !model.IsPassive && index == model.SelectedIndex;
            var isHovered = model.HoveredIndex == index;

            var stack = new StackPanel { HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
            stack.Children.Add(new Image
            {
                Source = EmojiRenderer.Render(entry.Emoji, pixels),
                Width = EmojiSize,
                Height = EmojiSize,
                Margin = new Thickness(0, 1, 0, 0),
            });
            stack.Children.Add(new TextBlock
            {
                Text = (index + 1).ToString(),
                FontSize = 9.5,
                FontWeight = FontWeights.SemiBold,
                Foreground = isSelected ? _accent : _tertiary,
                HorizontalAlignment = HorizontalAlignment.Center,
                Margin = new Thickness(0, -1, 0, 0),
            });

            var tile = new Border
            {
                Width = TileWidth,
                Height = TileHeight,
                CornerRadius = new CornerRadius(5),
                Background = isSelected ? _selection : isHovered ? _hover : Brushes.Transparent,
                Margin = new Thickness(index == 0 ? 0 : TileSpacing, 0, 0, 0),
                Child = stack,
                Cursor = Cursors.Hand,
                ToolTip = char.ToUpperInvariant(entry.Name[0]) + entry.Name[1..],
            };
            System.Windows.Automation.AutomationProperties.SetName(tile, $"{entry.Name}, {index + 1}");
            ToolTipService.SetInitialShowDelay(tile, 600);
            tile.MouseEnter += (_, _) => model.SetHovered(index);
            tile.MouseLeave += (_, _) =>
            {
                if (model.HoveredIndex == index) model.SetHovered(null);
            };
            tile.MouseLeftButtonUp += (_, _) =>
            {
                // Shift- or Alt-click does the opposite of the Enter action (replace ↔ add after).
                var opposite = Keyboard.Modifiers.HasFlag(ModifierKeys.Shift) || Keyboard.Modifiers.HasFlag(ModifierKeys.Alt);
                model.Commit(index, opposite);
            };
            row.Children.Add(tile);
        }
        return row;
    }

    private FrameworkElement CenteredText(string text, Brush brush, double minWidth) => new TextBlock
    {
        Text = text,
        FontSize = 12,
        Foreground = brush,
        MinWidth = minWidth,
        Height = TileHeight,
        TextAlignment = TextAlignment.Center,
        Padding = new Thickness(10, 12, 10, 0),
        TextTrimming = TextTrimming.CharacterEllipsis,
        MaxWidth = 360,
    };

    private FrameworkElement SearchRow()
    {
        var grid = new Grid { Height = SearchRowHeight, MinWidth = 236 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var icon = new TextBlock
        {
            Text = "\uE721",
            FontFamily = new FontFamily("Segoe Fluent Icons, Segoe MDL2 Assets"),
            FontSize = 11,
            Foreground = _secondary,
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(8, 0, 6, 0),
        };
        Grid.SetColumn(icon, 0);
        grid.Children.Add(icon);

        var field = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        var hasQuery = Model.Query.Length > 0;
        field.Children.Add(new TextBlock
        {
            Text = hasQuery ? Model.Query : "",
            FontSize = 12.5,
            FontWeight = FontWeights.Medium,
            Foreground = _primary,
            VerticalAlignment = VerticalAlignment.Center,
            TextTrimming = TextTrimming.CharacterEllipsis,
            MaxWidth = 220,
        });
        _caret = new Rectangle { Width = 1.2, Height = 15, Fill = _primary, Margin = new Thickness(1, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center };
        field.Children.Add(_caret);
        if (!hasQuery)
        {
            field.Children.Add(new TextBlock
            {
                Text = "Search emoji",
                FontSize = 12.5,
                Foreground = _tertiary,
                Margin = new Thickness(2, 0, 0, 0),
                VerticalAlignment = VerticalAlignment.Center,
            });
        }
        Grid.SetColumn(field, 1);
        grid.Children.Add(field);
        _caretBlink.Start();

        var hint = new TextBlock
        {
            Text = Model.DefaultAction == InsertAction.Replace ? "Enter replace · Tab add" : "Enter add · Tab replace",
            FontSize = 10.5,
            Foreground = _tertiary,
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(10, 0, 8, 0),
        };
        Grid.SetColumn(hint, 2);
        grid.Children.Add(hint);

        return new Border { CornerRadius = new CornerRadius(5), Background = _subtle, Child = grid, Margin = new Thickness(0, 0, 0, Inset) };
    }
}
