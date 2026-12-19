using System.Windows.Media;
using Microsoft.Win32;

namespace EmojiPicker;

/// <summary>Light/dark colours that follow the Windows app theme and accent colour.</summary>
public static class Theme
{
    public static bool IsDark
    {
        get
        {
            using var key = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
            return key?.GetValue("AppsUseLightTheme") is int light && light == 0;
        }
    }

    public static Color Accent
    {
        get
        {
            using var key = Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\DWM");
            if (key?.GetValue("AccentColor") is int abgr)
            {
                var value = unchecked((uint)abgr);
                return Color.FromRgb((byte)(value & 0xFF), (byte)((value >> 8) & 0xFF), (byte)((value >> 16) & 0xFF));
            }
            return Color.FromRgb(0x00, 0x67, 0xC0);
        }
    }

    public static Brush Frozen(Color color)
    {
        var brush = new SolidColorBrush(color);
        brush.Freeze();
        return brush;
    }

    public static Brush BarBackground => Frozen(IsDark ? Color.FromRgb(0x2C, 0x2C, 0x2C) : Color.FromRgb(0xF9, 0xF9, 0xF9));
    public static Brush BarBorder => Frozen(IsDark ? Color.FromArgb(0x40, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x24, 0x00, 0x00, 0x00));
    public static Brush PrimaryText => Frozen(IsDark ? Colors.White : Color.FromRgb(0x1A, 0x1A, 0x1A));
    public static Brush SecondaryText => Frozen(IsDark ? Color.FromArgb(0xB0, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x9E, 0x00, 0x00, 0x00));
    public static Brush TertiaryText => Frozen(IsDark ? Color.FromArgb(0x78, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x72, 0x00, 0x00, 0x00));
    public static Brush Hover => Frozen(IsDark ? Color.FromArgb(0x1A, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x12, 0x00, 0x00, 0x00));
    public static Brush Subtle => Frozen(IsDark ? Color.FromArgb(0x10, 0xFF, 0xFF, 0xFF) : Color.FromArgb(0x0B, 0x00, 0x00, 0x00));
    public static Brush Selection => Frozen(Color.FromArgb(IsDark ? (byte)0x55 : (byte)0x38, Accent.R, Accent.G, Accent.B));
    public static Brush AccentBrush => Frozen(IsDark ? Lighten(Accent) : Accent);

    private static Color Lighten(Color c) =>
        Color.FromRgb((byte)(c.R + (255 - c.R) * 0.45), (byte)(c.G + (255 - c.G) * 0.45), (byte)(c.B + (255 - c.B) * 0.45));
}
