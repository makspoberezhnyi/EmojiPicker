# EmojiPicker for Windows

The Windows version of EmojiPicker shows live emoji suggestions while you type in any app, plus a Ctrl+Shift+E search bar.
It is a tray app written in C# / .NET 8 and WPF. It needs Windows 10 (version 1809) or later. It uses the same emoji catalog (`macos/Sources/EmojiPickerCore/Resources/emojis.json`) and the same matching rules as the [macOS version](../macos/README.md).

## Use

- **Type a word** in any text field. When it matches an emoji, a small bar appears under the cursor. Press **1–9** or click to pick one. Press **Esc** to hide the bar, or just keep typing.
- **Ctrl+Shift+E** opens the full search for the word at the cursor, or for an empty search if there is no word. In this bar:
  - Type to search.
  - **Enter** replaces the word and **Tab** adds the emoji after it. Swap these in settings.
  - **Arrow keys** move between results.
- **Tray icon**: left-click opens settings, which hold a Try-it box, the Suggest-while-typing switch, the Enter key behavior, skin tone, Start with Windows and recent emoji. Right-click opens a menu with Quit.

## Build and run

You need the .NET 8 SDK.

```sh
cd windows
dotnet test tests/EmojiPicker.Core.Tests        # matcher / extractor / buffer tests
dotnet run --project src/EmojiPicker -- --open  # --open shows the settings flyout on start
```

To build a single self-contained exe that runs without .NET installed:

```sh
dotnet publish src/EmojiPicker -c Release -r win-x64 --self-contained -p:PublishSingleFile=true -o dist
```

## Layout

| Path | What |
| --- | --- |
| `src/EmojiPicker.Core` | Platform-free C# port of `macos/Sources/EmojiPickerCore`: catalog, matcher, word extraction, typing buffer, usage store |
| `tests/EmojiPicker.Core.Tests` | xUnit port of the Swift tests |
| `src/EmojiPicker` | The tray app: keyboard/mouse hooks, UI Automation caret reading, input injection, suggestion bar, settings |
| `scripts/` | `gen_emoji_property.py` regenerates `EmojiProperty.g.cs` from Unicode `emoji-data.txt`; `make_icon.py` builds `EmojiPicker.ico` |

Data is stored in `%APPDATA%\EmojiPicker`: `settings.json`, `usage.json`, and `error.log` if something fails.

## Known limitations

- **Flags** show as letters (for example "UA"). The Windows emoji font has no flag glyphs.
- **Apps running as administrator** can't receive suggestions or typed emoji unless EmojiPicker also runs as administrator. This is a Windows security rule.
- **Password fields** are skipped. These are detected through UI Automation and the Win32 `ES_PASSWORD` style.
- **CJK input methods** don't get live suggestions. Ctrl+Shift+E still works.
- **Replacing a word** works by sending Backspace keystrokes. Apps that change what you type as you type it, such as some autocompleting editors, can occasionally go wrong. If the emoji can't be typed at all, it is copied to the clipboard instead.
