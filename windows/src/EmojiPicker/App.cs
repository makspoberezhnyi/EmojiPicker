using System.Diagnostics;
using System.Media;
using System.Windows;
using System.Windows.Threading;
using EmojiPicker.Core;
using Forms = System.Windows.Forms;

namespace EmojiPicker;

public static class Program
{
    [STAThread]
    public static int Main(string[] args)
    {
        using var mutex = new Mutex(initiallyOwned: true, @"Local\EmojiPicker.SingleInstance", out var isFirst);
        if (!isFirst) return 0; // already running in the tray

        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        app.DispatcherUnhandledException += (_, e) =>
        {
            // A failure in one keystroke must never take the input hook (and the user's typing) down with it.
            Log(e.Exception);
            e.Handled = true;
        };
        AppController? controller = null;
        app.Startup += (_, _) =>
        {
            try
            {
                controller = new AppController();
                controller.Start();
                if (args.Contains("--open")) controller.OpenSettings();
                if (args.Contains("--demo")) controller.Demo();
            }
            catch (Exception ex)
            {
                Log(ex);
                MessageBox.Show($"EmojiPicker could not start.\n\n{ex.Message}", "EmojiPicker", MessageBoxButton.OK, MessageBoxImage.Error);
                app.Shutdown(1);
            }
        };
        app.Exit += (_, _) => controller?.Dispose();
        return app.Run();
    }

    public static void Log(Exception ex)
    {
        Debug.WriteLine(ex);
        try
        {
            Directory.CreateDirectory(UsageStore.DefaultDirectory);
            File.AppendAllText(Path.Combine(UsageStore.DefaultDirectory, "error.log"), $"{DateTime.Now:O} {ex}\n\n");
        }
        catch
        {
        }
    }
}

/// <summary>Wires everything together: catalog, bar, input hook, hot key, tray icon and settings. (The macOS AppDelegate.)</summary>
public sealed class AppController : IDisposable
{
    private readonly Settings _settings = Settings.Load();
    private readonly UsageStore _usage = new();
    private readonly TextTargets _targets = new();
    private readonly InputHook _hook = new();
    private EmojiMatcher _matcher = null!;
    private SuggestionPanel _panel = null!;
    private LiveCoordinator _live = null!;
    private HotKey _hotKey = null!;
    private bool _hotKeyRegistered;
    private SettingsWindow _settingsWindow = null!;
    private Forms.NotifyIcon _tray = null!;
    private DispatcherTimer _watchdog = null!;

    /// <summary>Where the emoji will go once one is picked.</summary>
    private CaptureContext? _activeContext;
    private bool _isCapturing;

    public void Start()
    {
        _matcher = new EmojiMatcher(EmojiCatalog.Renderable(EmojiCatalog.LoadBundled()));

        var model = new SuggestionBarModel(_matcher, _usage, () => _settings.SkinTone);
        _panel = new SuggestionPanel(model);
        model.Committed += (entry, action) => Commit(entry, action);
        _panel.Dismissed += () =>
        {
            if (!_isInserting) _activeContext = null;
        };

        _live = new LiveCoordinator(_panel, _matcher, _usage, _targets, _settings,
            isExplicitCaptureRunning: () => _isCapturing,
            setContext: context => _activeContext = context);
        _hook.Handler = _live.Handle;
        _hook.Start();

        _hotKey = new HotKey(HandleHotKey);
        _hotKeyRegistered = _hotKey.Register();

        _settingsWindow = new SettingsWindow(_settings, () => _usage.RecentEmojis(9), () => _hotKeyRegistered, () => _panel.IsShowing);
        _settings.Changed += () => _live.Refresh();
        CreateTray();

        // Windows quietly drops a low-level hook that once answered too slowly; notice and reinstall it.
        _watchdog = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(1500) };
        _watchdog.Tick += (_, _) =>
        {
            _hook.Revive();
            _live.Refresh();
        };
        _watchdog.Start();

        if (!_hotKeyRegistered)
            _tray.ShowBalloonTip(4000, "EmojiPicker", "Ctrl+Shift+E is used by another app. Suggestions while typing still work.", Forms.ToolTipIcon.Warning);
    }

    public void OpenSettings() => _settingsWindow.ShowNearTray();

    /// <summary>Development aid: shows the live bar for "hello" near the top-left of the main screen.</summary>
    public void Demo() =>
        _panel.PresentPassive("hello", _matcher.LiveSuggestions("hello", _usage.Snapshot()), new ScreenRect(200, 200, 1, 24), _settings.EnterAction);

    private void CreateTray()
    {
        var menu = new Forms.ContextMenuStrip();
        var open = new Forms.ToolStripMenuItem("Open EmojiPicker", null, (_, _) => _settingsWindow.ShowNearTray());
        open.Font = new System.Drawing.Font(open.Font, System.Drawing.FontStyle.Bold);
        var suggest = new Forms.ToolStripMenuItem("Suggest while typing") { CheckOnClick = true, Checked = _settings.LiveSuggestionsEnabled };
        suggest.CheckedChanged += (_, _) =>
        {
            _settings.LiveSuggestionsEnabled = suggest.Checked;
            _settings.Save();
        };
        menu.Opening += (_, _) => suggest.Checked = _settings.LiveSuggestionsEnabled;
        menu.Items.Add(open);
        menu.Items.Add(suggest);
        menu.Items.Add(new Forms.ToolStripSeparator());
        menu.Items.Add(new Forms.ToolStripMenuItem("Quit", null, (_, _) => Application.Current.Shutdown()));

        _tray = new Forms.NotifyIcon
        {
            Icon = EmojiRenderer.RenderIcon("🙂", 32),
            Text = "EmojiPicker — Ctrl+Shift+E",
            ContextMenuStrip = menu,
            Visible = true,
        };
        _tray.MouseUp += (_, e) =>
        {
            if (e.Button == Forms.MouseButtons.Left) _settingsWindow.Toggle();
        };
    }

    // MARK: Hot key

    private async void HandleHotKey()
    {
        if (_panel.IsShowing)
        {
            // Pressing the shortcut again closes the full picker…
            if (_panel.Mode == SuggestionPanel.PresentationMode.Interactive)
            {
                _panel.Dismiss();
                return;
            }
            // …while on the live bar it means "show me more": fall through to the full search.
        }
        if (_isCapturing) return;

        var (typedWord, typedSpace) = _live.TypedWord();
        _live.WillBeginExplicitCapture();
        if (_panel.IsShowing) _panel.Dismiss();
        _isCapturing = true;
        try
        {
            var context = await _targets.CaptureExplicitAsync(_matcher, typedWord, typedSpace);
            if (context is null)
            {
                SystemSounds.Beep.Play(); // password field
                return;
            }
            _activeContext = context;
            _panel.Present(context.Word, context.Anchor, _settings.EnterAction);
        }
        finally
        {
            _isCapturing = false;
        }
    }

    // MARK: Commit

    private bool _isInserting;

    private async void Commit(EmojiEntry entry, InsertAction action)
    {
        var context = _activeContext;
        if (context is null)
        {
            _panel.Dismiss();
            return;
        }

        _usage.RecordSelection(entry.Emoji);
        _settingsWindow.RefreshRecents();
        _live.DidCommit();

        _activeContext = null;
        _isInserting = true;
        _panel.Dismiss();
        _live.InsertionStarted();
        try
        {
            // Never send input from inside the hook callback that delivered the picking key.
            await Task.Yield();
            if (!await _targets.InsertAsync(entry.Emoji, action, context))
                _tray.ShowBalloonTip(2500, "EmojiPicker", $"Copied {entry.Emoji} — press Ctrl+V to paste", Forms.ToolTipIcon.None);
        }
        catch (Exception ex)
        {
            Program.Log(ex);
        }
        finally
        {
            _isInserting = false;
            _live.InsertionFinished();
        }
    }

    public void Dispose()
    {
        _watchdog?.Stop();
        _hook.Dispose();
        _hotKey?.Dispose();
        if (_tray is not null)
        {
            _tray.Visible = false;
            _tray.Dispose();
        }
    }
}
