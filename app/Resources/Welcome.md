# Welcome to Mica

Every note is a plain Markdown file in a folder you choose. Write as usual: the syntax disappears, and comes back when you touch it.

## Start here

- [x] Open Mica
- [ ] Type `/` on a new line to see every format, or use **Aa** in the corner
- [ ] Press **⌘P** to search, or to create a note
- [ ] Right-click a card to give it a color or a star
- [ ] Pick a style from the palette in the corner, then its font, separator and *Glass*
- [ ] Connect your agents from **Mica → Connect an Agent**

> [!TIP]
> Notes changed by an agent update here while you watch. ⌘Z takes an agent's change back too.

## What you can write

Text can be **bold**, *italic*, ~~crossed out~~, ==highlighted== or `code`. Links go [to the web](https://commonmark.org) or to a note, like [[Ideas]]. Keys look like <kbd>⌘</kbd> <kbd>B</kbd>, and footnotes work too.[^1]

1. Lists number themselves
2. Tab moves an item in
   - and mixes with bullets
     - as deep as you need
3. Shift-Tab moves it back

| Shortcut | What it does | Where |
|:--|:--|--:|
| ⌘P | Search every note, or create one | Everywhere |
| ⌘/ | Show the Markdown source | Editor |
| ⌘L | Turn a line into a task | Editor |
| Tab | Next cell, or a new row at the end | Tables |

```swift
// Code is colored. Click the language name to copy it.
func greet(_ name: String) -> String {
    return "Hello, \(name)!"
}
```

Math sits in the line, like $e^{i\pi} + 1 = 0$, or on its own:

$$
\int_{-\infty}^{\infty} e^{-x^2}\,dx = \sqrt{\pi}
$$

Diagrams come from Mermaid:

```mermaid
graph LR
  You --> Mica
  Agent -- MCP --> Mica
  Mica --> F[Markdown files]
```

> Quotes keep their voice.
> > And can be nested.

---

[^1]: Everything is drawn on your Mac. Nothing is sent anywhere.
