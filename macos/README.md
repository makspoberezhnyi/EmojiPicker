# EmojiPicker for macOS

The macOS version of EmojiPicker is a menu bar app written in Swift 6 with SwiftUI and AppKit. It needs macOS 14 or later. The Windows version is in [`../windows`](../windows/README.md).

## Use

- **Type a word** in any text field. When it matches an emoji, a small bar appears under the cursor. Press **1–9** or click to pick one. Press **Esc** to hide the bar, or just keep typing.
- **⌃⇧E** opens the full search for the word at the cursor. In this bar:
  - Type to search.
  - **Return** replaces the word and **Tab** adds the emoji after it. Swap these in settings.
  - **Arrow keys** move between results.
- **Menu bar icon** opens settings: a "Try it here" field, Suggest while typing, the Return key behavior, skin tone and recent emoji.

### Accessibility permission

EmojiPicker needs **Accessibility** access to read what you type in other apps and to insert emoji there. Grant it in System Settings → Privacy & Security → Accessibility. The menu bar icon turns orange while access is missing.

Without the permission:
- ⌃⇧E still works.
- Picked emoji are copied to the clipboard for you to paste.
- The "Try it here" field works fully.

## Build and run

You need Xcode 16 or a Swift 6 toolchain.

```sh
cd macos
swift test             # core library tests
swift run EmojiPicker   # run from source
scripts/build_app.sh   # build and sign dist/EmojiPicker.app
```

`build_app.sh` signs with your Apple Development identity if you have one, so the Accessibility permission survives rebuilds. Without one, it falls back to ad-hoc signing. Set `CODESIGN_IDENTITY` to choose a specific identity.

## Layout

| Path | What |
| --- | --- |
| `Sources/EmojiPickerCore` | Platform-free logic: catalog, matcher, word extraction, typing buffer, usage store. Also holds `Resources/emojis.json`, which the Windows app shares |
| `Sources/EmojiPicker` | The menu bar app: event tap, Accessibility text access, input synthesis, suggestion bar, settings |
| `Tests/EmojiPickerCoreTests` | Core library tests. The Windows port runs the same tests in C# |
| `scripts/generate_emojis.py` | Regenerates `emojis.json` from Unicode emoji data and CLDR keywords |
| `scripts/build_app.sh` | Packages and signs `dist/EmojiPicker.app` |

Usage history is stored in `~/Library/Application Support/EmojiPicker`.
