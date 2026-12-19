# EmojiPicker for Windows

## Install

1. [Download `EmojiPicker-x64.msi`](https://github.com/makspoberezhnyi/EmojiPicker/releases/latest/download/EmojiPicker-x64.msi) and run it. If SmartScreen says "Windows protected your PC", click **More info**, then **Run anyway**. This appears because the installer isn't code-signed.
2. The install needs no admin rights. EmojiPicker opens, adds itself to the Start menu, and starts with Windows. You can turn startup off in its settings.

To remove it, go to Settings → Apps → Installed apps → EmojiPicker → Uninstall.

## Use

- **Type a word** in any text field. When it matches an emoji, a bar appears under the cursor. Press **1–9** or click to pick one. Press **Esc** to hide the bar, or just keep typing.
- **Ctrl+Shift+E** searches all emoji, starting with the word at the cursor. **Enter** replaces the word and **Tab** adds the emoji after it.
- **The tray icon**: left-click opens settings (Try-it box, Suggest while typing, Enter key behavior, skin tone, Start with Windows, recent emoji). Right-click to quit.

## Known limitations

- **Flags** show as letters (for example "UA"), because the Windows emoji font has no flags.
- **Apps running as administrator** don't get suggestions unless EmojiPicker also runs as administrator.
- **Chinese, Japanese and Korean input methods** don't get suggestions as you type, but Ctrl+Shift+E works.

## Development

You need the .NET 8 SDK.

```sh
cd windows
dotnet test tests/EmojiPicker.Core.Tests   # run the tests
dotnet run --project src/EmojiPicker       # run from source
```

To build the installer (`dist\EmojiPicker-<version>-x64.msi`), run this in PowerShell:

```powershell
powershell -ExecutionPolicy Bypass -File scripts\build_installer.ps1 -Version 1.0.0
```
