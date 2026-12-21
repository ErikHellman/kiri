# site

Kiri's website, https://kiri.hellsoft.se: static HTML, CSS and one script, no build step and no framework. `.github/workflows/pages.yml` publishes this folder with GitHub Pages on every push to `main` that changes it. Open `index.html` in a browser to check a change.

- `index.html` the page; `privacy.html` what Kiri collects (it must match `App/Kiri/Telemetry.swift`); `style.css` the Honey look (`docs/DESIGN.md`) with Nunito from `fonts/` (SIL OFL); `main.js` points the download buttons at the newest release's `.dmg` through the GitHub API, falling back to the releases page.
- The feature cards sit in a grid of four columns at full width, so keep their number a multiple of four.
- `assets/` images (screenshots, theme pictures, icon, social card) are written by `node scripts/promo/promo.mjs` (Node and Playwright) from the window captures in `docs/promo/shots`. Change the script or the captures and run it again, rather than editing the images.
- `CNAME` is the custom domain, for reference; the Pages settings hold the real one.
