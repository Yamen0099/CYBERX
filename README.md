# CYBERX Design System v1.0

A responsive, bilingual (English/Arabic) static homepage concept for the CYBERX cybersecurity learning platform.

## Run locally

No build tools are required for this design preview.

1. Extract the ZIP file.
2. Open `index.html` in a modern browser.
3. Use the language switch in the header to preview Arabic/English.

For best results, serve the folder with a local static server:

```bash
python -m http.server 8000
```

Then visit `http://localhost:8000`.

## Files

- `index.html` — homepage structure and sample sections
- `styles.css` — responsive visual system and RTL support
- `script.js` — bilingual text switching and mobile navigation
- `assets/cyberx-mark.svg` — original editable vector mark

## Design decisions

- Brand: CYBERX
- Tagline: Learn. Practice. Defend.
- Primary background: #080D18
- Panels: #0D1625 / #101D30
- Accent cyan: #52D6F5
- Secondary blue: #4B8CFF
- Typography: DM Sans + IBM Plex Sans Arabic

## Important scope note

This is a visual prototype only. Login, course playback, payments, certificates, and lab execution are illustrative UI sections and are not connected to a backend. The sample certificate is explicitly marked as a demo preview.
