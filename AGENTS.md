# Mica, for agents

Mica is a native Markdown notes app for macOS. This file tells you how to install it for someone, how to connect to it, and how to work on the code.

## Install it for the user

1. Check the Mac. All of this must hold, or stop and tell the user which one does not:

   ```sh
   uname -m                      # arm64
   sw_vers -productVersion       # 26 or later
   xcodebuild -version           # Xcode, not only the Command Line Tools
   cargo --version               # Rust
   ```

   - No Xcode: the user installs it from the App Store. If it is installed but not found: `sudo xcode-select -s /Applications/Xcode.app` (the user runs it, it asks for their password).
   - No Rust: ask first, then use https://rustup.rs.

2. Get the code and build it, in a folder the user agrees with. It takes about a minute.

   ```sh
   git clone https://github.com/mdnicolae/mica.git
   cd mica
   ./build.sh
   ```

3. Install it. This **replaces** `/Applications/Mica.app`. If Mica is open, ask the user to quit it first. Notes are kept somewhere else and are not touched.

   ```sh
   ./build.sh install
   open /Applications/Mica.app
   ```

No Apple Developer account is needed. Without a certificate the app is signed for this Mac only.

**To update:** `git pull`, then step 3 again.

## What to leave to the user

- The password of the notes and Touch ID. Never ask for the password, type it or store it. It cannot be recovered.
- Permission windows of macOS (folders, Apple Notes, iCloud Drive).
- Turning encryption or iCloud Drive on or off.

## Connect to the notes (MCP)

The app brings a small local server that talks over stdio. Mica does not have to be open. Ask before you add it to the user's settings: it lets an agent read and change their notes.

```sh
claude mcp add --scope user mica -- "/Applications/Mica.app/Contents/MacOS/mica-mcp"
```

For other clients, the command is `/Applications/Mica.app/Contents/MacOS/mica-mcp`, with no arguments.

Tools: `list_notes`, `search_notes`, `list_tasks`, `read_note`, `write_note`, `edit_note`, `append_note`, `move_note`, `trash_note`, `open_note`. They work only inside the folders opened in Mica, and cannot read encrypted notes.

What you read goes wherever you send it. Read only the notes the task needs.

## Where things are

| | |
|---|---|
| Notes | `~/Mica`, or `iCloud Drive/Mica` when the user turns sync on |
| Settings | `~/Library/Application Support/Mica/config.json` |
| Own styles | see **Styles → … → Show Styles in Finder** |

## Work on the code

- `core/`: Rust. Markdown parser (`md.rs`), code colors (`hl.rs`), files and search (`files.rs`), encryption (`vault.rs`), MCP server (`main.rs`).
- `app/Sources/`: Swift and AppKit. No SwiftUI, no packages.
- `app/Resources/`: styles, backdrops, KaTeX and Mermaid.

```sh
./test.sh    # core and editor tests
./shots.sh   # needs ./build.sh first; walks through the app, saves pictures in build/shots
```

Rules:

- Run both before a pull request. Both must end with `0 failed`.
- The app makes no network requests. Keep it that way.
- Tests use `MICA_CONFIG`, with a copy of `app/Tests/Sample`. Never point them at real notes.
- No personal data in the repo: put your bundle id and certificate in `local.sh`, which git ignores (see `env.sh`).
- Keep it fast: a 10 KB note opens in under 10 ms, and `./test.sh` prints the times.
