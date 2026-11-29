# Plugin Sync

Move your third-party Omarchy shell plugins to another machine with one portable
`plugins.json` file. Built-in `omarchy.*` plugins are never exported or imported.

![Plugin Sync panel](preview.png)

## Install

```bash
omarchy plugin add https://github.com/jinzoro/omarchy-plugin-sync.git --enable
```

The icon appears in the bar's right section. Open it from the bar or from
Super+Space → **Plugin Sync**. To add that menu entry yourself:

```bash
python3 ~/.config/omarchy/plugins/jinzoro.plugin-sync/bin/setup-menu.py enable
# disable / status also work
```

## Remove

```bash
python3 ~/.config/omarchy/plugins/jinzoro.plugin-sync/bin/setup-menu.py disable
omarchy plugin disable jinzoro.plugin-sync
omarchy plugin remove jinzoro.plugin-sync
```

The menu script edits only its guarded block and leaves a `.bak.plugin-sync`
backup. An exported `plugins.json` is a separate file in your home folder and
is not deleted on removal.

## Dependencies

- Omarchy Quattro shell CLI (`omarchy`, `omarchy-shell`)
- Python 3 standard library
- `git` for reading local checkouts and optional commit pinning
- `wl-copy` / `wl-paste` for clipboard copy/paste

The helper makes no network requests of its own; the only clone is performed by
the official `omarchy plugin add` command.

## Usage

1. **Installed** lists every third-party plugin with its author, version,
   enabled state, git remote, and commit. Local and symlinked development
   plugins are marked **Not portable**.
2. **Export** writes `~/omarchy-plugins.json` by default. Use **Choose** for a
   different location, optionally include bar layout positions, then press
   **Export**. Plugins without a plain HTTPS git remote are skipped with a
   warning. **Copy as text** puts the same JSON on the clipboard for moving
   without a file.
3. **Import** reads a `plugins.json` from disk or clipboard paste. **Dry run**
   previews which plugins would install, which are already installed, and which
   conflict. The real **Import** asks for confirmation first, then installs each
   plugin with `omarchy plugin add <url> --enable` (or without `--enable` for
   plugins that were off). A failing plugin does not stop the others. Optional
   switches pin the saved commit and restore the saved bar positions.

Keyboard: `Tab` cycles Installed / content / actions, arrows move and switch,
`Enter` activates, `Esc` closes a dialog or the panel.

## Example plugins.json

```json
{
  "format": "omarchy-plugin-sync",
  "schemaVersion": 1,
  "generatedAt": "2026-11-29T12:00:00+00:00",
  "generator": "jinzoro.plugin-sync",
  "plugins": [
    {
      "id": "dev.git",
      "name": "Git",
      "author": "Someone",
      "version": "1.2.0",
      "enabled": true,
      "gitUrl": "https://github.com/example/omarchy-git.git",
      "commit": "0123456789abcdef0123456789abcdef01234567",
      "bar": { "section": "right", "index": 6, "settings": {} }
    },
    {
      "id": "local.notes",
      "name": "Notes",
      "author": "Me",
      "version": "0.1.0",
      "enabled": false,
      "gitUrl": "https://github.com/example/omarchy-notes.git",
      "commit": "fedcba9876543210fedcba9876543210fedcba98"
    }
  ],
  "barLayout": {
    "right": [
      { "id": "dev.git", "index": 6, "settings": {} }
    ]
  }
}
```

`barLayout` is optional and off by default in the UI. Only plugin positions for
plugins in the export are restored; built-in widgets and unrelated settings are
left alone.

## Security and limits

- Exports contain only ids, names, URLs, commits, enabled flags, and positions —
  no tokens, SSH keys, credentials, or local paths.
- Only plain `https://` URLs without a query or userinfo are portable; SSH,
  `http`, `file`, transport helpers, symlinked plugins, and folders without a git
  checkout are flagged and skipped.
- The helper makes no network requests itself. The only clone is the official
  `omarchy plugin add`, which validates manifests and refuses duplicate ids.
- Plugins are unsandboxed shell code. Import always warns and asks for
  confirmation before installing anything.
- Import is idempotent: a second run sees the ids already installed and changes
  nothing.
- The in-panel picker only shows files under your home folder and never follows
  symlinks. Export files are written atomically with mode `0600`.

## Development

```bash
omarchy plugin validate .                       # manifest schema
python3 -m unittest discover -s tests -v        # helper tests (offline)
python3 bin/plugin-sync.py list                 # inspect this machine
```

The UI follows Omarchy's kit (`qs.Ui` `Panel`, `KeyboardPanel`, `Button`,
`TextField`, `ToggleSwitch`) and reads theme colors from `qs.Commons.Color`.
Text is rendered as plain text, never rich text. Strings live in `i18n/en.json`
and can be translated by adding another locale file.

MIT licensed.
