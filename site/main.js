// Kiri's website. Four small things, all optional: the page works without them.

const reduce = matchMedia("(prefers-reduced-motion: reduce)");

// 1. The download buttons point at the latest release's disk image. Without
//    this (or if GitHub's API is unreachable) they open the latest release's
//    page, which has the same file on it.
(async () => {
  try {
    const res = await fetch("https://api.github.com/repos/ErikHellman/kiri/releases/latest", {
      headers: { Accept: "application/vnd.github+json" },
    });
    if (!res.ok) return;
    const release = await res.json();
    const dmg = (release.assets || []).find((a) => a.name.endsWith(".dmg"));
    if (dmg) {
      for (const a of document.querySelectorAll(".js-download")) a.href = dmg.browser_download_url;
    }
    const version = (release.tag_name || "").replace(/^v/, "");
    if (version) {
      for (const el of document.querySelectorAll(".js-version")) el.textContent = `Version ${version}, free`;
    }
  } catch {
    // Keep the links to the release page.
  }
})();

// 2. The theme picker shows Kiri in the theme chosen, when there is a picture
//    of it (assets/themes/<id>-light.webp, or -dark in dark mode); otherwise
//    the picture of all six stays.
const blurbs = {
  honey: "Warm cream and amber. Kiri's own.",
  matcha: "Green tea and rice paper.",
  sakura: "Cherry blossom on soft blush.",
  tide: "Sea glass and deep water.",
  lavender: "Dusky violet and lilac.",
  graphite: "Quiet greys, one blue accent.",
};
const picture = document.querySelector(".js-theme-shot");
const blurb = document.querySelector(".js-theme-blurb");
const buttons = [...document.querySelectorAll(".theme")];
const dark = matchMedia("(prefers-color-scheme: dark)");
let chosen = null;

function show(id) {
  chosen = id;
  for (const b of buttons) b.setAttribute("aria-checked", String(b.dataset.theme === id));
  blurb.textContent = blurbs[id];
  const src = `assets/themes/${id}-${dark.matches ? "dark" : "light"}.webp`;
  const next = new Image();
  next.onload = () => {
    if (chosen !== id) return;
    const swap = () => {
      picture.src = src;
      picture.alt = `Kiri in the ${id[0].toUpperCase() + id.slice(1)} theme`;
      picture.classList.remove("fading");
    };
    if (reduce.matches) return swap();
    picture.classList.add("fading");
    setTimeout(swap, 200);
  };
  next.src = src;
}

for (const b of buttons) b.addEventListener("click", () => show(b.dataset.theme));
arrowKeys(document.querySelector(".themes"), buttons, (b) => show(b.dataset.theme));
dark.addEventListener("change", () => chosen && show(chosen));
// Start on Honey, if its picture is there.
show("honey");

// Arrow keys move between the radios, as in a native radio group.
function arrowKeys(group, radios, choose) {
  group.addEventListener("keydown", (e) => {
    const i = radios.indexOf(document.activeElement);
    if (i < 0) return;
    const step = { ArrowRight: 1, ArrowDown: 1, ArrowLeft: -1, ArrowUp: -1 }[e.key];
    if (!step) return;
    e.preventDefault();
    const b = radios[(i + step + radios.length) % radios.length];
    b.focus();
    choose(b);
  });
}

// 3. The clips play while they are on the screen, and each has a button that
//    pauses it. Phones get the tall clips. With Reduce Motion a clip keeps the
//    browser's controls and waits. Nothing loads before it is near the screen.
document.documentElement.classList.add("js");
const phone = matchMedia("(max-width: 640px)");
const clips = [...document.querySelectorAll("video[data-clip]")];
const near = new Set();

function load(video) {
  const base = `assets/video/${video.dataset.clip}${phone.matches ? "-tall" : ""}`;
  if (video.dataset.base === base) return;
  video.dataset.base = base;
  video.poster = `${base}.webp`;
  video.src = `${base}.mp4`;
}

function update(video) {
  const wanted = video.dataset.visible && !video.dataset.stopped && !reduce.matches;
  if (!wanted) return video.pause();
  // A jump to a section can show a clip before the loader has seen it. A new
  // source stops the clip, so set the source first.
  near.add(video);
  load(video);
  // (Some browsers return no promise.)
  video.play()?.catch(() => {});
}

const loader = new IntersectionObserver((entries) => {
  for (const { target, isIntersecting } of entries) {
    if (!isIntersecting) continue;
    near.add(target);
    loader.unobserve(target);
    load(target);
  }
}, { rootMargin: "600px" });

const player = new IntersectionObserver((entries) => {
  for (const { target, isIntersecting } of entries) {
    if (isIntersecting) target.dataset.visible = "yes";
    else delete target.dataset.visible;
    update(target);
  }
}, { threshold: 0.25 });

for (const video of clips) {
  const toggle = document.createElement("button");
  toggle.className = "clip-toggle paused";
  toggle.innerHTML = '<svg viewBox="0 0 24 24" aria-hidden="true"><path class="pause" d="M6 4h4v16H6zM14 4h4v16h-4z"/><path class="play" d="M7 4l13 8-13 8z"/></svg>';
  const state = () => {
    toggle.classList.toggle("paused", video.paused);
    toggle.setAttribute("aria-label", video.paused ? "Play the clip" : "Pause the clip");
  };
  state();
  video.addEventListener("play", state);
  video.addEventListener("pause", state);
  toggle.addEventListener("click", () => {
    if (video.paused) delete video.dataset.stopped;
    else video.dataset.stopped = "yes";
    update(video);
  });
  video.after(toggle);
  loader.observe(video);
  player.observe(video);
}

function controls() {
  for (const video of clips) {
    video.controls = reduce.matches;
    video.nextElementSibling.hidden = reduce.matches;
    update(video);
  }
}
controls();
reduce.addEventListener("change", controls);
phone.addEventListener("change", () => {
  for (const video of near) {
    load(video);
    update(video);
  }
});

// 4. The formats section shows the clip of the kind of file chosen.
const kinds = {
  pdf: ["Highlight text, add notes and text boxes, draw with a pen, and save it all in the PDF itself.",
    "Kiri highlights text in a PDF, draws on it with the pen, adds a note and saves"],
  office: ["Read Word, Excel and PowerPoint files, and Pages, Numbers and Keynote too, without the apps that made them.",
    "A Word document, an Excel sheet and a PowerPoint presentation open in Kiri"],
  csv: ["Flip a CSV file from text to a table. Sort by any column, and filter to the rows you need. The file never changes.",
    "A CSV file as a table, sorted by a column and filtered to 228 of 1,204 rows"],
  files: ["Calendars and mails as a person reads them, MIDI files that play, and every character of a font.",
    "A calendar, a mail, a MIDI file with a player and a font open in Kiri"],
  pictures: ["Zoom into pictures and SVGs, and see what is in a zip, a tarball, a 7z or an installer without unpacking it.",
    "Kiri zooms into an SVG picture and shows the files in a zip archive"],
  programs: ["Find a function in a program or a library, and double-click it to see its bytes. Any file can show its bytes.",
    "Kiri lists the functions of a program, finds one by name and shows its bytes"],
};
const picks = document.querySelector(".js-picks");
const pickButtons = [...picks.querySelectorAll("button")];
const pickVideo = document.querySelector(".js-pick-video");

function pick(button) {
  for (const b of pickButtons) {
    b.setAttribute("aria-checked", String(b === button));
    b.tabIndex = b === button ? 0 : -1;
  }
  const id = button.dataset.pick;
  if (pickVideo.dataset.clip === id) return;
  document.querySelector(".js-pick-text").textContent = kinds[id][0];
  pickVideo.setAttribute("aria-label", kinds[id][1]);
  pickVideo.dataset.clip = id;
  delete pickVideo.dataset.stopped;
  load(pickVideo);
  update(pickVideo);
}

for (const b of pickButtons) b.addEventListener("click", () => pick(b));
arrowKeys(picks, pickButtons, pick);
pick(pickButtons[0]);
picks.hidden = false;
