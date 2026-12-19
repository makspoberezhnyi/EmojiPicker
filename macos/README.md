# EmojiPicker for macOS

## Install

1. [Download `EmojiPicker.dmg`](https://github.com/makspoberezhnyi/EmojiPicker/releases/latest/download/EmojiPicker.dmg), open it and drag **EmojiPicker** onto **Applications**.
2. Open EmojiPicker from Applications. macOS blocks the first launch because the app isn't notarized by Apple. Go to System Settings → Privacy & Security, scroll down, and click **Open Anyway**.
   If macOS says the app "is damaged", run `xattr -dr com.apple.quarantine /Applications/EmojiPicker.app` in Terminal and open it again.
3. Allow **Accessibility** access when asked. EmojiPicker needs it to read what you type and to insert emoji. You can also turn it on in System Settings → Privacy & Security → Accessibility. Until you do, the menu bar icon is orange and picked emoji are copied to the clipboard instead.

## Use

- **Type a word** in any text field. When it matches an emoji, a bar appears under the cursor. Press **1–9** or click to pick one. Press **Esc** to hide the bar, or just keep typing.
- **⌃⇧E** searches all emoji, starting with the word at the cursor. **Return** replaces the word and **Tab** adds the emoji after it.
- **The menu bar icon** opens settings: a "Try it here" field, Suggest while typing, Return key behavior, skin tone and recent emoji.

## Development

You need Xcode 16 or a Swift 6 toolchain.

```sh
cd macos
swift test             # run the tests
swift run EmojiPicker  # run from source
scripts/make_dmg.sh    # build dist/EmojiPicker-<version>.dmg
```
