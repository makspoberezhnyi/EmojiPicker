using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Effects;
using System.Windows.Shapes;
using EmojiPicker.Core;
using static EmojiPicker.Native;

namespace EmojiPicker;

/// <summary>
/// The tray flyout: status, a "Try it" field, the settings, and recently used emoji. Opens above the tray and
/// hides when it loses focus, like the macOS menu bar popover.
/// </summary>
public sealed class SettingsWindow : Window
{
    private readonly Settings _settings;
    private readonly Func<IReadOnlyList<string>> _recents;
    private readonly Func<bool> _hotKeyRegistered;
    private readonly Func<bool> _isSuggestionBarVisible;

    private TextBox _tryIt = null!;
    private TextBlock _copiedNote = null!;
    private Panel _recentRow = null!;
    private Panel _tonePicker = null!;
    private TextBlock _status = null!;
    private Ellipse _statusDot = null!;
    private Border _root = null!;

    private Brush _fg = Brushes.Black, _secondary = Brushes.Gray, _tertiary = Brushes.Gray, _card = Brushes.White,
        _cardBorder = Brushes.LightGray, _hover = Brushes.Transparent, _selection = Brushes.Transparent;

    public SettingsWindow(Settings settings, Func<IReadOnlyList<string>> recents, Func<bool> hotKeyRegistered, Func<bool> isSuggestionBarVisible)
    {
        _settings = settings;
        _recents = recents;
        _hotKeyRegistered = hotKeyRegistered;
        _isSuggestionBarVisible = isSuggestionBarVisible;

        Title = "EmojiPicker";
        Width = 340;
        SizeToContent = SizeToContent.Height;
        WindowStyle = WindowStyle.None;
        AllowsTransparency = true;
        Background = Brushes.Transparent;
        ResizeMode = ResizeMode.NoResize;
        ShowInTaskbar = false;
        Topmost = true;
        FontFamily = new FontFamily("Segoe UI Variable Text, Segoe UI");
        FontSize = 13;
        UseLayoutRounding = true;

        Deactivated += (_, _) =>
        {
            // The suggestion bar never takes focus, but keep the flyout while it is up anyway.
            if (!_isSuggestionBarVisible()) Hide();
        };
        PreviewKeyDown += (_, e) =>
        {
            if (e.Key == Key.Escape && !_isSuggestionBarVisible())
            {
                Hide();
                e.Handled = true;
            }
        };
        Build();
    }

    // MARK: Showing

    /// <summary>Shows the flyout in the corner above the tray, on the monitor under the mouse.</summary>
    /// <summary>Scale of the monitor the flyout opens on, known before it is shown there, so emoji images are rendered sharp.</summary>
    private double _scale = 1;

    public void ShowNearTray()
    {
        GetCursorPos(out var cursor);
        var monitor = MonitorFromPoint(cursor, MONITOR_DEFAULTTONEAREST);
        GetDpiForMonitor(monitor, 0, out var dpi, out _);
        var scale = dpi > 0 ? dpi / 96.0 : 1;
        _scale = scale;

        var draft = _tryIt.Text;
        Build();
        _tryIt.Text = draft;
        _tryIt.CaretIndex = draft.Length;
        Opacity = 0;
        Show();
        UpdateLayout();
        var info = new MONITORINFO { cbSize = System.Runtime.InteropServices.Marshal.SizeOf<MONITORINFO>() };
        GetMonitorInfo(monitor, ref info);
        var work = info.rcWork;
        var mon = info.rcMonitor;
        var width = ActualWidth * scale;
        var height = ActualHeight * scale;
        var margin = 4 * scale;

        // Follow the taskbar: whichever edge the work area gave up.
        double x = work.Right - width - margin, y = work.Bottom - height - margin;
        if (work.Top > mon.Top) y = work.Top + margin;
        if (work.Left > mon.Left) x = work.Left + margin;
        var hwnd = new System.Windows.Interop.WindowInteropHelper(this).Handle;
        SetWindowPos(hwnd, HWND_TOPMOST, (int)x, (int)y, 0, 0, SWP_NOSIZE);
        Activate();
        BeginAnimation(OpacityProperty, new System.Windows.Media.Animation.DoubleAnimation(1, TimeSpan.FromMilliseconds(120)));
        _tryIt.Focus();
        Keyboard.Focus(_tryIt);
    }

    public void Toggle()
    {
        if (IsVisible) Hide();
        else ShowNearTray();
    }

    public void RefreshRecents()
    {
        if (IsLoaded) FillRecents();
    }

    // MARK: Layout

    private void ApplyTheme()
    {
        var dark = Theme.IsDark;
        _fg = Theme.PrimaryText;
        _secondary = Theme.SecondaryText;
        _tertiary = Theme.TertiaryText;
        _card = Theme.Frozen(dark ? Color.FromRgb(0x2B, 0x2B, 0x2B) : Colors.White);
        _cardBorder = Theme.Frozen(dark ? Color.FromArgb(0x18, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x14, 0, 0, 0));
        _hover = Theme.Hover;
        _selection = Theme.Selection;
        Foreground = _fg;
    }

    private void Build()
    {
        ApplyTheme();
        var dark = Theme.IsDark;
        var stack = new StackPanel { Margin = new Thickness(14, 12, 14, 10) };

        stack.Children.Add(Header());
        stack.Children.Add(TryItField());
        stack.Children.Add(SettingsCard());
        stack.Children.Add(RecentSection());
        stack.Children.Add(Footer());

        _root = new Border
        {
            Background = Theme.Frozen(dark ? Color.FromRgb(0x20, 0x20, 0x20) : Color.FromRgb(0xF3, 0xF3, 0xF3)),
            BorderBrush = Theme.Frozen(dark ? Color.FromArgb(0x30, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x20, 0, 0, 0)),
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(8),
            Margin = new Thickness(12),
            Child = stack,
            Effect = new DropShadowEffect { BlurRadius = 20, ShadowDepth = 4, Direction = 270, Opacity = 0.3 },
        };
        Content = _root;
        FillRecents();
        UpdateStatus();
    }

    private FrameworkElement Header()
    {
        var grid = new Grid { Margin = new Thickness(2, 0, 2, 10) };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var scale = _scale;
        var icon = new Image { Source = EmojiRenderer.Render("🙂", (int)(26 * scale)), Width = 26, Height = 26, Margin = new Thickness(0, 0, 10, 0) };
        grid.Children.Add(icon);

        var titles = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        titles.Children.Add(new TextBlock { Text = "EmojiPicker", FontWeight = FontWeights.SemiBold, FontSize = 14 });
        var statusRow = new StackPanel { Orientation = Orientation.Horizontal };
        _statusDot = new Ellipse { Width = 6, Height = 6, Margin = new Thickness(0, 1, 6, 0), VerticalAlignment = VerticalAlignment.Center };
        _status = new TextBlock { FontSize = 11.5, Foreground = _secondary };
        statusRow.Children.Add(_statusDot);
        statusRow.Children.Add(_status);
        titles.Children.Add(statusRow);
        Grid.SetColumn(titles, 1);
        grid.Children.Add(titles);

        var chip = new Border
        {
            Background = Theme.Subtle,
            BorderBrush = _cardBorder,
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(4),
            Padding = new Thickness(6, 2, 6, 3),
            VerticalAlignment = VerticalAlignment.Center,
            Child = new TextBlock { Text = "Ctrl+Shift+E", FontSize = 11.5, Foreground = _secondary },
            ToolTip = "Press Ctrl+Shift+E to search emoji for the word before the cursor",
        };
        Grid.SetColumn(chip, 2);
        grid.Children.Add(chip);
        return grid;
    }

    private void UpdateStatus()
    {
        var ready = _hotKeyRegistered();
        _status.Text = ready ? "Ready" : "Ctrl+Shift+E is in use by another app";
        _statusDot.Fill = Theme.Frozen(ready ? Color.FromRgb(0x2E, 0xB8, 0x4D) : Color.FromRgb(0xF0, 0x9A, 0x1A));
    }

    private FrameworkElement TryItField()
    {
        var placeholder = new TextBlock
        {
            Text = "Try it: type “fire” or “pizza”",
            Foreground = _tertiary,
            Margin = new Thickness(11, 8, 0, 0),
            IsHitTestVisible = false,
        };
        _tryIt = new TextBox
        {
            MinHeight = 56,
            MaxHeight = 90,
            TextWrapping = TextWrapping.Wrap,
            AcceptsReturn = true,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            Padding = new Thickness(6, 6, 6, 6),
            Background = _card,
            Foreground = _fg,
            CaretBrush = _fg,
            BorderThickness = new Thickness(0),
            FontSize = 13.5,
        };
        _tryIt.TextChanged += (_, _) => placeholder.Visibility = _tryIt.Text.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
        var grid = new Grid();
        grid.Children.Add(_tryIt);
        grid.Children.Add(placeholder);
        return Card(grid, new Thickness(0, 0, 0, 10));
    }

    private Border Card(UIElement child, Thickness margin) => new()
    {
        Background = _card,
        BorderBrush = _cardBorder,
        BorderThickness = new Thickness(1),
        CornerRadius = new CornerRadius(6),
        Margin = margin,
        Padding = new Thickness(2),
        Child = child,
    };

    private FrameworkElement SettingsCard()
    {
        var rows = new StackPanel();
        rows.Children.Add(Row("Suggest while typing", Toggle(_settings.LiveSuggestionsEnabled, on =>
        {
            _settings.LiveSuggestionsEnabled = on;
            _settings.Save();
        })));
        rows.Children.Add(Divider());

        var enter = new ComboBox { Width = 150, FontSize = 12.5 };
        enter.Items.Add("Replaces word");
        enter.Items.Add("Adds after word");
        enter.SelectedIndex = _settings.EnterAction == InsertAction.Replace ? 0 : 1;
        enter.SelectionChanged += (_, _) =>
        {
            _settings.EnterAction = enter.SelectedIndex == 0 ? InsertAction.Replace : InsertAction.Append;
            _settings.Save();
        };
        rows.Children.Add(Row("Enter key", enter));
        rows.Children.Add(Divider());

        _tonePicker = new StackPanel { Orientation = Orientation.Horizontal };
        FillTones();
        rows.Children.Add(Row("Skin tone", _tonePicker));
        rows.Children.Add(Divider());

        rows.Children.Add(Row("Start with Windows", Toggle(Settings.StartsWithWindows, on =>
        {
            try { Settings.StartsWithWindows = on; } catch { }
        })));
        return Card(rows, new Thickness(0, 0, 0, 10));
    }

    private void FillTones()
    {
        _tonePicker.Children.Clear();
        var scale = _scale;
        foreach (var tone in SkinToneExtensions.All)
        {
            var isSelected = _settings.SkinTone == tone;
            var button = new Border
            {
                Width = 26,
                Height = 26,
                CornerRadius = new CornerRadius(5),
                Background = isSelected ? _selection : Brushes.Transparent,
                Child = new Image { Source = EmojiRenderer.Render(tone.HandSample(), (int)(18 * scale)), Width = 18, Height = 18 },
                ToolTip = tone.Title(),
                Cursor = Cursors.Hand,
                Margin = new Thickness(1, 0, 0, 0),
            };
            System.Windows.Automation.AutomationProperties.SetName(button, $"{tone.Title()} skin tone");
            button.MouseEnter += (_, _) => { if (_settings.SkinTone != tone) button.Background = _hover; };
            button.MouseLeave += (_, _) => { if (_settings.SkinTone != tone) button.Background = Brushes.Transparent; };
            button.MouseLeftButtonUp += (_, _) =>
            {
                _settings.SkinTone = tone;
                _settings.Save();
                FillTones();
            };
            _tonePicker.Children.Add(button);
        }
    }

    private FrameworkElement RecentSection()
    {
        var stack = new StackPanel();
        var header = new Grid { Margin = new Thickness(4, 0, 4, 4) };
        header.Children.Add(new TextBlock { Text = "Recent", FontWeight = FontWeights.SemiBold, FontSize = 12, Foreground = _secondary });
        _copiedNote = new TextBlock { FontSize = 12, Foreground = _secondary, HorizontalAlignment = HorizontalAlignment.Right };
        header.Children.Add(_copiedNote);
        stack.Children.Add(header);
        _recentRow = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(6, 6, 6, 6), MinHeight = 30 };
        stack.Children.Add(Card(_recentRow, new Thickness(0, 0, 0, 8)));
        return stack;
    }

    private void FillRecents()
    {
        _recentRow.Children.Clear();
        var recents = _recents();
        if (recents.Count == 0)
        {
            _recentRow.Children.Add(new TextBlock { Text = "Emoji you pick show up here.", Foreground = _secondary, Margin = new Thickness(4, 6, 0, 6) });
            return;
        }
        var scale = _scale;
        foreach (var emoji in recents.Take(9))
        {
            var button = new Border
            {
                Width = 32,
                Height = 32,
                CornerRadius = new CornerRadius(5),
                Background = Brushes.Transparent,
                Child = new Image { Source = EmojiRenderer.Render(emoji, (int)(22 * scale)), Width = 22, Height = 22 },
                ToolTip = $"Copy {emoji}",
                Cursor = Cursors.Hand,
            };
            System.Windows.Automation.AutomationProperties.SetName(button, $"Copy {emoji}");
            button.MouseEnter += (_, _) => button.Background = _hover;
            button.MouseLeave += (_, _) => button.Background = Brushes.Transparent;
            button.MouseLeftButtonUp += async (_, _) =>
            {
                ClipboardSnapshot.SetText(emoji);
                _copiedNote.Text = $"Copied {emoji}";
                await Task.Delay(1300);
                if (_copiedNote.Text == $"Copied {emoji}") _copiedNote.Text = "";
            };
            _recentRow.Children.Add(button);
        }
    }

    private FrameworkElement Footer()
    {
        var grid = new Grid { Margin = new Thickness(4, 0, 0, 0) };
        var version = typeof(SettingsWindow).Assembly.GetName().Version;
        grid.Children.Add(new TextBlock { Text = $"v{version?.ToString(3) ?? "1.0"}", FontSize = 11.5, Foreground = _tertiary, VerticalAlignment = VerticalAlignment.Center });
        var quit = new Button
        {
            Content = "Quit",
            HorizontalAlignment = HorizontalAlignment.Right,
            Padding = new Thickness(14, 3, 14, 4),
            FontSize = 12,
        };
        quit.Click += (_, _) => Application.Current.Shutdown();
        grid.Children.Add(quit);
        return grid;
    }

    // MARK: Small controls

    private FrameworkElement Row(string title, FrameworkElement control)
    {
        var grid = new Grid { Margin = new Thickness(10, 7, 8, 7), MinHeight = 28 };
        grid.Children.Add(new TextBlock { Text = title, VerticalAlignment = VerticalAlignment.Center });
        control.HorizontalAlignment = HorizontalAlignment.Right;
        control.VerticalAlignment = VerticalAlignment.Center;
        grid.Children.Add(control);
        return grid;
    }

    private FrameworkElement Divider() => new Border { Height = 1, Background = _cardBorder, Margin = new Thickness(10, 0, 10, 0) };

    /// <summary>A Windows 11 style toggle switch.</summary>
    private FrameworkElement Toggle(bool initial, Action<bool> changed)
    {
        var on = initial;
        var accent = Theme.Frozen(Theme.Accent);
        var offBorder = _secondary;
        var knob = new Ellipse { Width = 12, Height = 12 };
        var track = new Border
        {
            Width = 40,
            Height = 20,
            CornerRadius = new CornerRadius(10),
            BorderThickness = new Thickness(1),
            Child = knob,
            Cursor = Cursors.Hand,
            Focusable = true,
        };
        void Apply()
        {
            track.Background = on ? accent : Brushes.Transparent;
            track.BorderBrush = on ? accent : offBorder;
            knob.Fill = on ? Brushes.White : offBorder;
            knob.HorizontalAlignment = on ? HorizontalAlignment.Right : HorizontalAlignment.Left;
            knob.Margin = new Thickness(3, 0, 3, 0);
            System.Windows.Automation.AutomationProperties.SetItemStatus(track, on ? "On" : "Off");
        }
        void Flip()
        {
            on = !on;
            Apply();
            changed(on);
        }
        track.MouseLeftButtonUp += (_, _) => Flip();
        track.KeyDown += (_, e) =>
        {
            if (e.Key is Key.Space or Key.Enter)
            {
                Flip();
                e.Handled = true;
            }
        };
        Apply();
        return track;
    }
}
