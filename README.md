<img src="assets/icon.svg" width="64" height="64" alt="">

# EmojiPicker

Emoji suggestions as you type, in any app. Type a word like "pizza" or "fire", and a small bar with matching emoji appears under your cursor. Press 1–9 or click one to swap the word for that emoji.

## Download

**[⬇ Download for macOS](https://github.com/makspoberezhnyi/EmojiPicker/releases/latest/download/EmojiPicker.dmg)** (macOS 14 or later, Apple Silicon and Intel)
&nbsp;·&nbsp;
**[⬇ Download for Windows](https://github.com/makspoberezhnyi/EmojiPicker/releases/latest/download/EmojiPicker-x64.msi)** (Windows 10 1809 or later, 64-bit)

The installers aren't signed with a paid developer certificate, so your system warns you the first time you open the app. Follow the steps for [macOS](macos/README.md#install) or [Windows](windows/README.md#install). Older versions are on the [Releases](../../releases) page.

## Features

- **Suggestions as you type** in any text field. Password fields are skipped.
- **Search** all emoji with **Ctrl+Shift+E** (⌃⇧E on a Mac).
- **Replace or add after**: picking an emoji can replace the word or go after it.
- **Skin tone** for hand and people emoji.
- **Recent emoji** rank higher.

## Development

The macOS app is in [`macos/`](macos/README.md) (Swift) and the Windows app is in [`windows/`](windows/README.md) (C#). Both use the same emoji catalog and matching rules. To publish a release with both installers, push a tag such as `v1.1.0`.

Created in [T3 Code](https://t3.codes).
