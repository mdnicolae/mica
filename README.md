# Mica

A native Markdown notes app for macOS. Local files, no account, no server, no Electron.

![Mica](docs/mica.png)

I could not find an open source notes app that stays on my Mac, looks good, can encrypt my notes and works with agents. So I made one for myself.

## What it does

- **Plain Markdown files** in a folder you choose. The syntax disappears while you write and comes back when you touch it.
- **Native and light**: Rust core, Swift and AppKit on top. A 10 KB note opens in about 7 ms (measured on one Apple Silicon Mac).
- **Nothing on the internet**: no account, no telemetry, no network code of its own. Want sync? Keep the folder in iCloud Drive.
- **Encryption** (optional): XChaCha20-Poly1305 with a key from your password (Argon2id), and Touch ID.
- **Ready for agents**: a local MCP server reads, searches and edits notes over stdio.
- **Styles per note**: about 60, with their own fonts, separators and backdrops.
- Cards, tabs, folders, tasks, tables, `/` menu, KaTeX, Mermaid, and an import from Apple Notes.

| | |
|---|---|
| ![A note with a backdrop](docs/note.jpg) | ![Dark](docs/dark.jpg) |

## Build it

You need an Apple Silicon Mac with macOS 26 or later, [Xcode](https://developer.apple.com/xcode/) and [Rust](https://rustup.rs).

```sh
git clone https://github.com/mdnicolae/mica.git
cd mica
./build.sh install   # builds Mica.app and copies it to /Applications
```

**You do not need a paid Apple Developer account.** Without a certificate the app is signed only for your own Mac, and macOS may ask for folder access again after each build. A free Apple ID in Xcode gives you a certificate that avoids this. The paid program is only needed to hand out a ready-made, notarized app.

## Connect an agent

In Mica: **Mica → Connect an Agent**. For Claude Code, that is:

```sh
claude mcp add --scope user mica -- "/Applications/Mica.app/Contents/MacOS/mica-mcp"
```

Agents cannot read encrypted notes.

## About the encryption

- **Nobody has audited it.** Reviews are very welcome: [`core/src/vault.rs`](core/src/vault.rs), [`app/Sources/Vault.swift`](app/Sources/Vault.swift), [`app/Sources/Touch.swift`](app/Sources/Touch.swift).
- A forgotten password cannot be recovered.
- File and folder names stay readable. Only Mica's own folder is encrypted, not other folders you open.

## Contribute

Issues and pull requests are welcome. Good places to start:

- a review of the encryption
- a notarized release and a Homebrew cask
- accessibility
- Intel Macs
- export to PDF and HTML

```sh
./test.sh    # core and editor tests
./shots.sh   # walks through the app and saves pictures in build/shots
```

`core/` is the Rust part (parser, search, encryption, MCP server), `app/Sources/` is the interface. Most of the code was written with Claude Code.

## License

[MIT](LICENSE). Backdrops come from Unsplash under the [Unsplash License](https://unsplash.com/license), with authors in [Credits.txt](app/Resources/Backdrops/Credits.txt); the MIT license does not cover them. KaTeX and Mermaid are MIT, with their licenses in `app/Resources/render`.

The look is inspired by Craft. Mica is not affiliated with Craft Docs or Apple.
