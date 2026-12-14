# Hardware Dashboard

A LAN hardware monitor that turns the E Ink reader into a secondary display for your computer: clear gauges, trend charts and a minimal text mode. Includes a Mac collector script in the docs folder.

## Device and platform

Built for the XTEINK X4 Pro E Ink reader (InkApp devices such as S4 and X4 Classic where supported), written in Lua on the InkApp AI Studio platform. Current version: 1.0.0 (see `project-files/manifest.json`).

## Structure

- `project-files/` — the app source (Lua). Entry point and modules live here; `manifest.json` describes the app.
- `assets/` — icons and artwork in raw and `.xic` runtime form.
- `xtapp-studio/` — Studio project metadata from the export, kept so the project can be re-imported into InkApp AI Studio.

## Status

Maintained by Mark. Exported from InkApp AI Studio for open-source release; the feedback QR asset was removed from this public copy.

## License

MIT
