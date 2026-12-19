using System.Text.Json;
using EmojiPicker.Core;
using Microsoft.Win32;

namespace EmojiPicker;

/// <summary>The user's preferences, saved to <c>%APPDATA%\EmojiPicker\settings.json</c>.</summary>
public sealed class Settings
{
    public bool LiveSuggestionsEnabled { get; set; } = true;
    /// <summary>What Enter does: replace the word, or add the emoji after it (Tab does the other).</summary>
    public InsertAction EnterAction { get; set; } = InsertAction.Replace;
    public SkinTone SkinTone { get; set; } = SkinTone.None;

    public event Action? Changed;

    private static string FilePath => Path.Combine(UsageStore.DefaultDirectory, "settings.json");

    public static Settings Load()
    {
        try
        {
            return JsonSerializer.Deserialize<Settings>(File.ReadAllText(FilePath)) ?? new Settings();
        }
        catch
        {
            return new Settings();
        }
    }

    public void Save()
    {
        try
        {
            Directory.CreateDirectory(UsageStore.DefaultDirectory);
            File.WriteAllText(FilePath, JsonSerializer.Serialize(this, new JsonSerializerOptions { WriteIndented = true }));
        }
        catch
        {
        }
        Changed?.Invoke();
    }

    // MARK: Start with Windows (HKCU Run key, no admin rights needed)

    private const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    private const string RunValue = "EmojiPicker";

    public static bool StartsWithWindows
    {
        get
        {
            using var key = Registry.CurrentUser.OpenSubKey(RunKey);
            return key?.GetValue(RunValue) is string;
        }
        set
        {
            using var key = Registry.CurrentUser.CreateSubKey(RunKey);
            if (value && Environment.ProcessPath is { } path) key.SetValue(RunValue, $"\"{path}\"");
            else key.DeleteValue(RunValue, throwOnMissingValue: false);
        }
    }
}
