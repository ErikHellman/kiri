# site

The website of Kiri, https://kiri.hellsoft.se. It is static HTML and CSS with two scripts. It has no framework, and no build step except the press kit.

- `.github/workflows/pages.yml` publishes this folder with GitHub Pages. This occurs on each push to `main` that changes the folder or the files of the press kit. **A merge is therefore a publication.**
- To check a change, open `index.html` in a browser.

| File | Content |
|---|---|
| `index.html` | The page |
| `privacy.html` | What Kiri and the website collect. It must match `analytics.js`, `App/Kiri/Telemetry.swift` and the events in the app |
| `press.html` | The press kit: descriptions, facts, screenshots and the icon. It must match `docs/promo/press-facts.txt` |
| `press/` | The full-size pictures and the zip of the press kit. `scripts/promo/press-kit.sh` makes it from `docs/promo`, also in `pages.yml`. It is not in git, so run the script before you check the links of `press.html` |
| `style.css` | The Honey look (`docs/DESIGN.md`), with Nunito from `fonts/` (SIL OFL) |
| `main.js` | Points the download buttons to the `.dmg` of the newest release, through the GitHub API. If this fails, they go to the releases page. Also shows the chosen theme, plays the clips and shows the chosen kind of file |
| `analytics.js` | Counts visits with Vaka, project `kiri-web`. No cookies and no browser storage, so the site needs no cookie banner. `privacy.html` describes what it sends |
| `assets/` | Screenshots, theme pictures, the icon and the social card |
| `assets/press/` | Small previews for `press.html`, 720 pixels wide, of the pictures in `docs/promo/shots` |
| `assets/video/` | The clips and the tour, without sound, each with a poster. A `-tall` clip is for phones |
| `CNAME` | The custom domain, only for reference. The Pages settings contain the real one |

- The feature cards are in a grid of four columns at full width. Keep their number a multiple of four.
- `node scripts/promo/promo.mjs` (Node and Playwright) writes `assets/` from the window captures in `docs/promo/shots`. Change the script or the captures and run it again. Do not edit the images.
- `scripts/promo/videos.sh` (ffmpeg and cwebp) writes `assets/video/` from the finished promo videos. Those videos are not in the repository. Git keeps each version of a clip, so make only the clips that change: `scripts/promo/videos.sh remote`.
- A clip loads when it is near the screen and plays while it is on the screen. It has a pause button. With Reduce Motion it does not start by itself. All videos loop, also the tour. Say in the text beside a clip what the clip shows.
- To check clips, serve the folder (`python3 -m http.server`) and use Safari or the WebKit of Playwright, and also Chrome. Jump to a section from the navigation and reload a few times: the clip must play each time. Fonts do not load from `file://`.
- The startup time on the page is a measurement of a release (`-KiriLaunchTiming YES`). Measure again before you change it, and correct the root `README.md` and `docs/FEATURES.md` too.
- A feature that is on `main` but not in a release has the label "In the next version" (`class="soon"`). Remove the label when the release is out.
- When a feature changes, compare `index.html` and `press.html` with the root `README.md` and `docs/FEATURES.md`. If the change affects how the site is built or published, update `ARCHITECTURE.md` (section 19) and the root `README.md` in the same pull request.
