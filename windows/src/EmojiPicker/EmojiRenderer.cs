using System.Windows.Media;
using System.Windows.Media.Imaging;
using Vortice.DCommon;
using Vortice.Direct2D1;
using Vortice.DirectWrite;
using Vortice.DXGI;
using Vortice.Mathematics;
using Vortice.WIC;

namespace EmojiPicker;

/// <summary>
/// Draws emoji in full colour. WPF's own text stack renders Segoe UI Emoji in monochrome, so emoji are drawn with
/// Direct2D + DirectWrite (which understands colour fonts) into bitmaps, cached per emoji and pixel size.
/// Use from the UI thread only.
/// </summary>
public static class EmojiRenderer
{
    private static readonly ID2D1Factory1 D2D = D2D1.D2D1CreateFactory<ID2D1Factory1>();
    private static readonly IDWriteFactory DWrite = Vortice.DirectWrite.DWrite.DWriteCreateFactory<IDWriteFactory>();
    private static readonly IWICImagingFactory Wic = new();
    private static readonly Dictionary<(string, int), BitmapSource> Cache = new();

    /// <summary>A square bitmap of <paramref name="emoji"/>, <paramref name="pixels"/> device pixels on each side.</summary>
    public static BitmapSource Render(string emoji, int pixels)
    {
        pixels = Math.Clamp(pixels, 8, 512);
        if (Cache.TryGetValue((emoji, pixels), out var cached)) return cached;

        var size = (uint)pixels;
        using var bitmap = Wic.CreateBitmap(size, size, Vortice.WIC.PixelFormat.Format32bppPBGRA, BitmapCreateCacheOption.CacheOnLoad);
        var properties = new RenderTargetProperties(
            RenderTargetType.Default,
            new Vortice.DCommon.PixelFormat(Format.B8G8R8A8_UNorm, Vortice.DCommon.AlphaMode.Premultiplied),
            96, 96, RenderTargetUsage.None, FeatureLevel.Default);
        using (var target = D2D.CreateWicBitmapRenderTarget(bitmap, properties))
        using (var format = DWrite.CreateTextFormat("Segoe UI Emoji", FontWeight.Normal, Vortice.DirectWrite.FontStyle.Normal, FontStretch.Normal, pixels * 0.74f))
        using (var brush = target.CreateSolidColorBrush(new Color4(0.5f, 0.5f, 0.5f, 1)))
        {
            format.TextAlignment = TextAlignment.Center;
            format.ParagraphAlignment = ParagraphAlignment.Center;
            format.WordWrapping = WordWrapping.NoWrap;
            target.TextAntialiasMode = Vortice.Direct2D1.TextAntialiasMode.Grayscale;
            target.BeginDraw();
            target.Clear(new Color4(0, 0, 0, 0));
            // Nudge up slightly: emoji sit low in the font's line box.
            target.DrawText(emoji, format, new Rect(-pixels, -pixels * 0.04f, pixels * 3, pixels), brush, DrawTextOptions.EnableColorFont | DrawTextOptions.Clip);
            target.EndDraw();
        }

        var stride = pixels * 4;
        var buffer = new byte[stride * pixels];
        bitmap.CopyPixels((uint)stride, buffer);
        var source = BitmapSource.Create(pixels, pixels, 96, 96, PixelFormats.Pbgra32, null, buffer, stride);
        source.Freeze();
        Cache[(emoji, pixels)] = source;
        return source;
    }

    /// <summary>An icon (for the tray) made from an emoji.</summary>
    public static System.Drawing.Icon RenderIcon(string emoji, int pixels)
    {
        var source = Render(emoji, pixels);
        var stride = pixels * 4;
        var buffer = new byte[stride * pixels];
        source.CopyPixels(buffer, stride, 0);
        using var bmp = new System.Drawing.Bitmap(pixels, pixels, System.Drawing.Imaging.PixelFormat.Format32bppPArgb);
        var data = bmp.LockBits(new System.Drawing.Rectangle(0, 0, pixels, pixels), System.Drawing.Imaging.ImageLockMode.WriteOnly, bmp.PixelFormat);
        System.Runtime.InteropServices.Marshal.Copy(buffer, 0, data.Scan0, buffer.Length);
        bmp.UnlockBits(data);
        var handle = bmp.GetHicon();
        try
        {
            return (System.Drawing.Icon)System.Drawing.Icon.FromHandle(handle).Clone();
        }
        finally
        {
            Native.DestroyIcon(handle);
        }
    }
}
