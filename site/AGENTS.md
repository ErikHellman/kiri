# site

The website of Kiri, https://kiri.hellsoft.se. It is static HTML and CSS with one script. It has no build step and no framework.

- `.github/workflows/pages.yml` publishes this folder with GitHub Pages. This occurs on each push to `main` that changes the folder. **A merge is therefore a publication.**
- To check a change, open `index.html` in a browser.

| File | Content |
|---|---|
| `index.html` | The page |
| `privacy.html` | What Kiri collects. It must match `App/Kiri/Telemetry.swift` and the events in the app |
| `style.css` | The Honey look (`docs/DESIGN.md`), with Nunito from `fonts/` (SIL OFL) |
| `main.js` | Points the download buttons to the `.dmg` of the newest release, through the GitHub API. If this fails, they go to the releases page |
| `assets/` | Screenshots, theme pictures, the icon and the social card |
| `CNAME` | The custom domain, only for reference. The Pages settings contain the real one |

- The feature cards are in a grid of four columns at full width. Keep their number a multiple of four.
- `node scripts/promo/promo.mjs` (Node and Playwright) writes `assets/` from the window captures in `docs/promo/shots`. Change the script or the captures and run it again. Do not edit the images.
- When a feature changes, compare `index.html` with the root `README.md` and `docs/FEATURES.md`. If the change affects how the site is built or published, update `ARCHITECTURE.md` (section 19) and the root `README.md` in the same pull request.
