// Individual grid tiles/thumbnails fade + rise in as they scroll
// into view, instead of the whole grid popping in at once —
// each item is observed once and released as soon as it fires.
const itemRevealObserver =
  "IntersectionObserver" in window
    ? new IntersectionObserver(
        (entries) => {
          entries.forEach((entry) => {
            if (!entry.isIntersecting) return;
            entry.target.classList.add("in");
            itemRevealObserver.unobserve(entry.target);
          });
        },
        { rootMargin: "0px 0px -6% 0px", threshold: 0.05 },
      )
    : null;

function revealItem(node) {
  node.classList.add("reveal");
  if (itemRevealObserver) itemRevealObserver.observe(node);
  else node.classList.add("in");
}

// Thumbnails wipe in bottom-to-top the moment their own bytes are
// in, independent of the cell's scroll-in reveal above — so a
// slow image doesn't just pop once the cell has already settled.
function revealOnLoad(img) {
  img.addEventListener("load", () => img.classList.add("loaded"), { once: true });
}

// Every photo of an album or a car has a small copy in thumbs/, at the
// same place as in images/, made by the admin when it saves.
const THUMB_W = 640; // same in admin.html
function thumbSrc(src) {
  return src.replace(/^images\//, "thumbs/").replace(/\.\w+$/, ".jpg");
}

// Shows the small copy, or the photo itself if it has none yet. With
// `full` (its width, and the size it is shown at), the browser takes the
// photo itself on screens where the small copy would look soft.
function setThumb(img, src, full) {
  img.addEventListener(
    "error",
    () => {
      img.removeAttribute("srcset");
      img.src = src;
    },
    { once: true },
  );
  if (full) {
    img.sizes = full.sizes;
    img.srcset = thumbSrc(src) + " " + THUMB_W + "w, " + src + " " + full.w + "w";
  }
  img.src = thumbSrc(src);
}

// Numbered thumbnails opening the lightbox. `allPhotos`/`offset` let
// several grids on one page (one per car) number and browse as one set.
// `fulls`, if given, is setThumb's `full` for each photo.
function buildPhotoGrid(photos, title, allPhotos = photos, offset = 0, fulls = []) {
  const grid = el("div", "grid");
  photos.forEach((src, i) => {
    const n = offset + i;
    const cell = el("div", "grid-cell");
    cell.appendChild(el("span", "grid-idx", String(n + 1)));

    const btn = document.createElement("button");
    btn.type = "button";
    const thumb = el("div", "grid-thumb");
    const img = document.createElement("img");
    revealOnLoad(img);
    setThumb(img, src, fulls[i]);
    img.alt = title + " — photo " + (n + 1);
    img.dataset.lb = n;
    img.loading = "lazy";
    img.decoding = "async";
    thumb.appendChild(img);
    btn.appendChild(thumb);
    btn.addEventListener("click", () => openLightbox(allPhotos, n, img));
    cell.appendChild(btn);

    revealItem(cell);
    grid.appendChild(cell);
  });
  return grid;
}

// ============================================================
// LIGHTBOX — full-bleed photo viewer, arrow keys, swipe, esc
//
// The photo strip works exactly like the homepage's group
// carousel (see index.html): one absolutely-positioned <img> per
// photo, all laid out by a single function that only cares about
// each item's offset from the active index — centered at 0, a
// sliver peeking in at ±1, parked off-screen everywhere else.
// Changing the active index just recomputes that layout; the
// slide is the CSS transition animating between the old and new
// transform, not a JS-driven animation.
//
// Opening/closing additionally morphs the clicked thumbnail into
// the centered photo (and back) via the View Transitions API's
// shared-element matching — both images briefly carry the same
// view-transition-name, one in the "old" tree and one in the
// "new" tree, and the browser interpolates between them.
// ============================================================
const lb = document.getElementById("lb");
const lbLabels = (window.SITE_CONFIG && SITE_CONFIG.site && SITE_CONFIG.site.labels) || {};
if (lbLabels.close) document.getElementById("lbClose").textContent = lbLabels.close;
const lbStage = document.getElementById("lbStage");
const lbCounter = document.getElementById("lbCounter");
let lbPhotos = [];
let lbItems = []; // one <img> per photo, index-aligned with lbPhotos
let lbIndex = 0;
// Shooting data of the photos, from photo-info.js (built from the
// Lightroom originals), as a small spec sheet that belongs to its photo:
// beside it on a computer, under it on the phone strip.
const SPEC_ROWS = [
  ["Objectif", (i) => i.lens],
  ["Focale", (i) => i.focal && i.focal + "mm"],
  // what the framing looks like: the D7500's sensor crops by 1.5
  ["Focale éq.", (i) => i.focal35 && i.focal35 + "mm"],
  ["Ouverture", (i) => i.aperture && "f/" + i.aperture],
  ["Vitesse", (i) => i.exposure && i.exposure + " s"],
  ["ISO", (i) => i.iso],
];

// Fills every row, to take a full sheet's height.
const SPEC_PLACEHOLDER = { lens: "-", focal: 1, focal35: 1, aperture: 1, exposure: "-", iso: 1 };

// The config writes paths for the web ("R%C3%A9publique"), photo-info.js
// as they are on disk.
function photoInfo(src) {
  const all = window.PHOTO_INFO;
  if (!all || !src) return null;
  let key = src;
  try {
    key = decodeURIComponent(src);
  } catch (e) {}
  return all[key.replace(/^\.?\//, "").normalize("NFC")] || null;
}

function fillSpecs(dl, info) {
  dl.replaceChildren();
  if (!info) return dl;
  SPEC_ROWS.forEach(([label, get]) => {
    const value = get(info);
    if (value == null || value === "") return;
    const dt = document.createElement("dt");
    dt.textContent = label;
    const dd = document.createElement("dd");
    dd.textContent = value;
    dl.append(dt, dd);
  });
  return dl;
}

function lbUpdateMeta() {
  lbCounter.textContent = lbIndex + 1 + " / " + lbPhotos.length;
  // Strip: only the centred photo shows its sheet, not the neighbours
  // peeking in at the edges.
  if (lbFree) lbItems.forEach((img, k) => img.parentElement.classList.toggle("is-current", k === lbIndex));
}

// Strip: each photo's slot, all the same width, is what gets centred.
function lbSlot(img) {
  return img.closest(".lb-slot") || img;
}

// Phone: the photos are a strip scrolled freely by the finger instead of
// the carousel below (see .lb.free in gallery.css). Chosen on opening.
const lbPhone = matchMedia("(max-width: 700px)");
let lbFree = false;

// The grid stays mounted under the lightbox, so the thumbnail for any
// index is still on the page; a layout may have reordered it.
function findThumbImg(index) {
  return document.querySelector('.grid img[data-lb="' + index + '"]');
}

function lbSliverWidth() {
  return window.innerWidth < 700 ? 28 : 48;
}

// Shortest signed distance from `active` to `k`, wrapping around
// both ends of the array — so the photo after the last one is
// the first, and vice versa, and a sliver is always there to peek
// at no matter where in the set the active photo sits.
function wrapOffset(k, active, n) {
  let offset = k - active;
  if (offset > n / 2) offset -= n;
  else if (offset < -n / 2) offset += n;
  return offset;
}

// Beside the photo, its spec sheet: the gap plus its width at most. The
// photo and the sheet are centred together. Same 240 as gallery.css.
const LB_SPECS_GAP = 24;
const LB_SPECS_ROOM = 240;

// A photo's sheet follows it: against its right side, level with its
// bottom (the photo is centred on the height), seen only at the centre.
function placeItemSpecs(img, tx, op, H) {
  const specs = img._specs;
  if (!specs) return;
  const ty = H / 2 + img.offsetHeight / 2 - specs.offsetHeight;
  specs.style.transform = "translate3d(" + (tx + img.offsetWidth + LB_SPECS_GAP) + "px, " + ty + "px, 0)";
  specs.style.opacity = op;
}

function layoutLightbox() {
  if (lbFree) return; // the strip lays itself out
  const W = lbStage.clientWidth;
  const H = lbStage.clientHeight;
  const S = lbSliverWidth();
  const n = lbItems.length;
  const room = lb.classList.contains("has-specs") ? LB_SPECS_ROOM : 0;
  lbItems.forEach((img, k) => {
    const offset = wrapOffset(k, lbIndex, n);
    const w = img.offsetWidth;
    // In a small set, a photo wraps from one side to the other (with 3,
    // the left one becomes the right one). Sliding it there would cross
    // the screen in front of the others: instead it leaves at once and
    // comes in from just off-screen, on the side it now belongs to.
    const was = img.dataset.offset;
    img.dataset.offset = offset;
    if (was !== undefined && Math.abs(offset - was) > 1) {
      const parked = [img, img._specs].filter(Boolean);
      parked.forEach((node) => (node.style.transition = "none"));
      img.style.transform = "translate3d(" + (offset > 0 ? W + 40 : -w - 40) + "px, -50%, 0)";
      img.style.opacity = 0;
      placeItemSpecs(img, offset > 0 ? W + 40 : -w - 40 - LB_SPECS_ROOM, 0, H);
      img.getBoundingClientRect(); // commits that position before the slide
      parked.forEach((node) => (node.style.transition = ""));
    }
    let tx, op;
    if (offset === 0) {
      tx = (W - w - room) / 2;
      op = 1;
    } else if (offset === 1) {
      tx = W - S;
      op = 1;
    } else if (offset === -1) {
      tx = S - w;
      op = 1;
    } else if (offset > 1) {
      tx = W + 40;
      op = 0;
    } else {
      tx = -w - 40;
      op = 0;
    }
    img.style.transform = "translate3d(" + tx + "px, -50%, 0)";
    img.style.opacity = op;
    placeItemSpecs(img, tx, offset === 0 ? 1 : 0, H);
  });
}

// Only the active photo and its immediate neighbours need real
// pixels — everything else stays an empty <img> (data-src) until
// browsing brings it within range, so opening a 45-photo gallery
// doesn't fetch 45 full-resolution photos at once.
const LB_PRELOAD = 2;
function promoteLightbox() {
  const n = lbItems.length;
  lbItems.forEach((img, k) => {
    if (Math.abs(wrapOffset(k, lbIndex, n)) > LB_PRELOAD) return;
    const src = img.dataset.src;
    if (!src) return;
    delete img.dataset.src;
    // The small copy stands in until the photo is there. `sizes` makes it
    // count as a large image, so it takes the very same place.
    img.sizes = "2048px";
    img.srcset = thumbSrc(src) + " " + THUMB_W + "w";
    const full = new Image();
    full.src = src;
    img._full = full
      .decode()
      .catch(() => {})
      .then(() => {
        img.src = src;
        img.removeAttribute("srcset");
        img.removeAttribute("sizes");
      });
  });
}

function buildLightboxItems(photos) {
  lbStage.innerHTML = "";
  lbItems = photos.map((src, k) => {
    const img = document.createElement("img");
    img.className = "lb-item";
    img.alt = "Photo " + (k + 1) + " sur " + photos.length;
    img.decoding = "async";
    img.dataset.src = src;
    // Position/opacity are computed from the image's own size, which
    // isn't known until it loads — re-run the (animated) layout once
    // it does, or a photo that was still fetching settles into place
    // a beat late instead of landing where it belongs from the
    // start. Deliberately NOT the instant/no-anim version: that
    // forces transition:none on every item for a couple of frames,
    // and if a load happens to land mid-swipe it freezes whatever
    // slide is currently in flight — the swipe reads as instant
    // instead of animated. A plain re-layout only changes the
    // transform of the item whose size just became known; every
    // other item gets the same target it already had, which is a
    // no-op for an in-progress transition, not an interruption.
    img.addEventListener(
      "load",
      () => {
        if (lb.classList.contains("open")) layoutLightbox();
      },
    );
    if (lbFree) {
      const slot = document.createElement("div");
      slot.className = "lb-slot";
      const fig = document.createElement("div");
      fig.className = "lb-fig";
      fig.appendChild(img);
      // A photo without data still keeps a sheet's room, empty and unseen,
      // when others of the set have one: every photo sits in the same place.
      const info = photoInfo(src);
      if (info || lb.classList.contains("has-specs")) {
        fig.classList.add("has-specs");
        const dl = fillSpecs(document.createElement("dl"), info || SPEC_PLACEHOLDER);
        dl.className = "specs";
        if (!info) dl.style.visibility = "hidden";
        fig.appendChild(dl);
      }
      slot.appendChild(fig);
      lbStage.appendChild(slot);
    } else {
      lbStage.appendChild(img);
      const info = photoInfo(src);
      if (info) {
        img._specs = fillSpecs(document.createElement("dl"), info);
        img._specs.className = "specs lb-item-specs";
        lbStage.appendChild(img._specs);
      }
    }
    return img;
  });
}

// Snaps everything into its target position/opacity with no
// transition (used on open and on resize), instead of letting it
// slide in from each item's untouched default position.
function layoutLightboxInstant() {
  lbStage.classList.add("lb-no-anim");
  layoutLightbox();
  requestAnimationFrame(() =>
    requestAnimationFrame(() => lbStage.classList.remove("lb-no-anim")),
  );
}

// Strip: brings photo i to the centre.
function centreLbItem(i, smooth) {
  if (!lbItems[i]) return;
  const item = lbSlot(lbItems[i]);
  lbStage.scrollTo({
    left: item.offsetLeft - (lbStage.clientWidth - item.offsetWidth) / 2,
    behavior: smooth ? "smooth" : "auto",
  });
}

// Strip: the photo nearest the centre is the current one, for the
// counter, the photos to load, and the one to close back onto.
lbStage.addEventListener(
  "scroll",
  () => {
    if (!lbFree) return;
    const centre = lbStage.scrollLeft + lbStage.clientWidth / 2;
    let best = lbIndex;
    let bestGap = Infinity;
    lbItems.forEach((img, k) => {
      const item = lbSlot(img);
      const gap = Math.abs(item.offsetLeft + item.offsetWidth / 2 - centre);
      if (gap < bestGap) {
        bestGap = gap;
        best = k;
      }
    });
    if (best === lbIndex) return;
    lbIndex = best;
    promoteLightbox();
    lbUpdateMeta();
  },
  { passive: true },
);

function showLbIndex(i) {
  const n = lbPhotos.length;
  if (lbFree) {
    centreLbItem(Math.max(0, Math.min(i, n - 1)), true);
    return;
  }
  const next = ((i % n) + n) % n;
  if (next === lbIndex) return;
  lbIndex = next;
  promoteLightbox();
  layoutLightbox();
  lbUpdateMeta();
}

function openLightbox(photos, i, thumbImg) {
  lbPhotos = photos;
  lbIndex = (i + photos.length) % photos.length;
  lbFree = lbPhone.matches;
  lb.classList.toggle("free", lbFree);
  // Room for the spec sheet as soon as one photo of the set has one, so
  // the layout doesn't change from one photo to the next.
  lb.classList.toggle("has-specs", photos.some(photoInfo));
  document.body.style.overflow = "hidden";

  buildLightboxItems(photos);
  promoteLightbox();
  const activeImg = lbItems[lbIndex];

  const apply = () => {
    lb.classList.add("open");
    layoutLightboxInstant();
    if (lbFree) centreLbItem(lbIndex, false);
    lbUpdateMeta();
  };

  if (thumbImg && document.startViewTransition) {
    thumbImg.style.viewTransitionName = "lb-photo";
    const transition = document.startViewTransition(async () => {
      // The thumbnail can only grow into a photo whose size is known.
      await Promise.race([
        activeImg.decode().catch(() => activeImg._full),
        new Promise((done) => setTimeout(done, 250)),
      ]);
      activeImg.style.viewTransitionName = "lb-photo";
      apply();
      thumbImg.style.viewTransitionName = "";
    });
    // A rapid second interaction (e.g. closing before this one
    // settles) skips it; every promise on the transition object
    // rejects independently, so each needs its own no-op catch
    // or it surfaces as an unhandled rejection.
    transition.updateCallbackDone.catch(() => {});
    transition.ready.catch(() => {});
    transition.finished.catch(() => {}).finally(() => {
      activeImg.style.viewTransitionName = "";
    });
  } else {
    apply();
  }
}

function closeLightbox() {
  const thumbImg = findThumbImg(lbIndex);
  const activeImg = lbItems[lbIndex];
  document.body.style.overflow = "";

  const apply = () => lb.classList.remove("open");

  if (thumbImg && activeImg && document.startViewTransition) {
    activeImg.style.viewTransitionName = "lb-photo";
    const transition = document.startViewTransition(() => {
      thumbImg.style.viewTransitionName = "lb-photo";
      apply();
      activeImg.style.viewTransitionName = "";
    });
    transition.updateCallbackDone.catch(() => {});
    transition.ready.catch(() => {});
    transition.finished.catch(() => {}).finally(() => {
      thumbImg.style.viewTransitionName = "";
    });
  } else {
    apply();
  }
}

document.getElementById("lbClose").addEventListener("click", closeLightbox);
document.getElementById("lbPrev").addEventListener("click", () => showLbIndex(lbIndex - 1));
document.getElementById("lbNext").addEventListener("click", () => showLbIndex(lbIndex + 1));

window.addEventListener("keydown", (e) => {
  if (!lb.classList.contains("open")) return;
  if (e.key === "Escape") closeLightbox();
  else if (e.key === "ArrowRight") showLbIndex(lbIndex + 1);
  else if (e.key === "ArrowLeft") showLbIndex(lbIndex - 1);
});

let lbTouchX = 0;
lb.addEventListener(
  "touchstart",
  (e) => {
    lbTouchX = e.touches[0].clientX;
  },
  { passive: true },
);

// Phone: a tap on the white around the photos closes them, like the
// close button; a tap on a photo does nothing. A finger that moved was a
// swipe, not a tap.
let lbDownX = 0;
let lbDownY = 0;
lbStage.addEventListener("pointerdown", (e) => {
  lbDownX = e.clientX;
  lbDownY = e.clientY;
});
lbStage.addEventListener("click", (e) => {
  if (!lbPhone.matches || !lb.classList.contains("open")) return;
  if (Math.hypot(e.clientX - lbDownX, e.clientY - lbDownY) > 10) return;
  const onPhoto = lbItems.some((img) => {
    const r = img.getBoundingClientRect();
    return e.clientX >= r.left && e.clientX <= r.right && e.clientY >= r.top && e.clientY <= r.bottom;
  });
  if (!onPhoto) closeLightbox();
});
lb.addEventListener(
  "touchend",
  (e) => {
    if (lbFree) return; // the strip scrolls by itself
    const dx = e.changedTouches[0].clientX - lbTouchX;
    if (Math.abs(dx) < 40) return;
    showLbIndex(lbIndex + (dx < 0 ? 1 : -1));
  },
  { passive: true },
);

// Keeps the carousel's pixel-based layout correct across
// orientation changes / window resizes while it's open.
window.addEventListener("resize", () => {
  if (!lb.classList.contains("open")) return;
  if (lbFree) centreLbItem(lbIndex, false);
  else layoutLightboxInstant();
});
