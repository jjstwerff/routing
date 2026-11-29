<!-- Copyright (c) 2026 Jurjen Stellingwerff  SPDX-License-Identifier: LGPL-3.0-or-later -->
# PLAN-EDIT — the rough-layer editor, on the canvas seam

**Kind:** reference · **Status:** stale — unverified since 2026-08-03 · **Last verified:** 2026-08-03 · **Owns:** the sketch editor, and the route as an object you can pick up and change

> **Status (2026-07-22): re-seated and open.** The 2026-07-12 version of this doc was written against
> **Leaflet** and deferred with the note *"editing must be built once, on the canvas renderer's seam"*.
> [PLAN-MAP](PLAN-MAP.md) has landed, so that condition is met and this doc is rewritten against
> `browser/map.mjs` + `browser/store-app.mjs`. The **invariant survived the re-seat; the mechanisms did
> not** — §2 and §3 record which of the old doc's claims the probes killed.

**Goal.** The standalone app can **append** to a sketch and nothing else. `DESIGN.md` §1 makes editing the
rough layer *the* interaction — *"Correcting a wrong match = move the points, not the line"* — so the
missing half is: **see the sketch · insert · drag · delete · bulk-delete · undo.**

This is a **port**, not a redesign. The working implementation is **`rough.js`** at the repo root (366
lines, Leaflet, from the pre-loft-native app); `DESIGN.md` §1 is the design of record. Nothing here touches
the matcher — §2's probe P5 proves the kernel already supports every edit shape.

---

## 1. The one principle — only the rough layer is editable

**The rough sketch is the single source of truth and the ONLY editable geometry.** The matched line is a
pure function of the sketch and is never edited directly (`DESIGN.md` §1). To fix a wrong match you nudge a
**rough** point and re-match; *zoom is precision*, and the steering falls out of the matcher's deviation
cost — **no extra mechanism**.

---

## 2. Probes first — five premises tested against the running app

Run before designing, because the old doc's premises were eight weeks and one renderer stale. Driver:
`Input.dispatchMouseEvent` over CDP against `_site`, the same harness `tools/map_render_gate.sh` uses.
**Four of five came back ⚠.** Each is now a required assertion in §6.

| # | premise | verdict |
|---|---|---|
| **P1** | *"the app appends reliably; editing is the missing half"* | ⚠ **FALSE — a pan drag appends a spurious point.** `map.mjs:654` binds `mousedown`→pan-grab, `store-app.mjs:141` binds `click`→append; a browser fires `click` after a mouseup on the same element even if the pointer moved 200 px. Measured: drag (300,200)→(500,267) ⇒ **1 rough point** and a moved camera. Invisible for two months because a rough point renders as one unlabelled 4-px dot. |
| **P2** | *"`DOUBLE_TAP_MS` is Leaflet ceremony"* | ⚠ **FALSE — a double-click double-adds.** Two points at one spot. `rough.js`'s 250 ms / 12 px dedupe is load-bearing here too, and is a **precondition** for double-click-to-delete. |
| **P3** | *"draw the rough layer via the `onRender` seam"* | ⚠ **FALSE — `onRender` fires with `map._origin === null`**, i.e. *outside* the step-15 snapped-origin block (`map.mjs:909`). A line drawn there sits up to one device pixel off the map under it — the exact defect `map.mjs:905` records having already been fixed once for the sketch dots. **The seam must be extended, not consumed.** |
| **P4** | *"append is stale-free; only editing needs a chokepoint"* | ⚠ **FALSE — a click during a match is silently dropped.** `store-app.mjs:147` reads `if (sketch.length < 2 \|\| busy) return;` — the point is added, the re-match is not. Measured: 4 points, last two clicked 120 ms apart ⇒ the route ends **1417 m** from the last rough point. `busy` is also **shared with `ensureView`**, so a map load in flight swallows a match too. |
| **P5** | *"`match_incremental` covers insert/move/delete — no kernel work"* | ✅ **TRUE.** Insert and delete stay in the warm band, far from cold. |

**P5, measured** (`CPU_THROTTLE=4`, medians of 5, against the app's own `__perfHooks` baselines):

| | cold | repeat | warm (move) | **insert** | **delete** |
|---|---|---|---|---|---|
| ms | 1695 | 385 | 545 | **422** | **357** |

⚠ **The numbers are not publishable — the box was at load average 10 and the spreads are 1.24–2.44×**
(`CLAUDE.md`: *a profile without its spread is not a measurement*). The **verdict** survives the noise —
insert/delete sit at ~¼ of cold, in the same band as a move — but re-record the ms on a quiet box before
quoting them. The quiet-box references are cold **1450** / warm **343** (HANDOFF §1).

*A note on how P5 was nearly reported backwards.* The first run labelled a **warm repeat** "cold", making
insert/delete look like cold fallbacks. `store-app.mjs:862` documents that exact trap — *"two different
interactions wearing each other's names"* — and the app already ships the honest baselines
(`matchTrueCold` issues `reset`). **Use `__perfHooks`; do not hand-roll a baseline.** What `__perfHooks`
genuinely lacks is `matchInsert` / `matchDelete`, which E7 adds.

---

## 3. What did NOT survive the re-seat — the mechanism was Leaflet's, not the design's

**The "two stacked polylines" are not the load-bearing trick.** `rough.js` draws a fat `opacity: 0`,
`weight: 18` hit line under a `interactive: false` visible line. On a **canvas there is no hit testing at
all** — a transparent stroke is not a tap target, it is nothing. Porting the stacked pair literally
produces a decoration that catches no events.

What actually transfers is the **tolerance and the priority order**, which the stacked pair was merely
Leaflet's way of expressing:

| `rough.js` (Leaflet) | here (canvas) |
|---|---|
| `HIT_WEIGHT = 18` transparent polyline | segment hit if perpendicular screen distance **≤ 9 px** |
| `TOUCH_BOX = 30` marker icon | point hit if within **15 px** of the point |
| z-order: marker above hit line above map | explicit order: **point → segment → empty map** |
| `interactive: false` on the visible line | (nothing — a canvas stroke never receives events) |
| `L.LineUtil.closestPointOnSegment` | our own point-to-segment, in **screen** px via `seam.project` |

This is the over-unification guard of Design Protocol 1 applied to a *port*: the elegant-looking mechanism
was an artifact of the old substrate. Keep the constants, discard the trick.

**Also dead:** `map.mjs`'s `hitTest(x, y)` is a **stub returning `null`** (`map.mjs:1500`) and `seam`
exposes it. The old doc said the editor "rides the seam"; in fact the editor must **build** it.

---

## 4. The invariant, and the three points that enforce it

**Invariant.** *Every pointer event enters the app at exactly one place and leaves as at most one sketch
mutation; every sketch mutation leaves at exactly one place; and the sketch is the only state in between.*
A gesture never tested (insert-then-drag, delete-to-one-point, drag-during-a-match) is correct because it
is **a sketch mutation like every other**, and there is only one road in and one road out.

The old doc named **one** chokepoint (commit). P1 and P4 prove that is **necessary but not sufficient** —
both failures happen where no commit exists yet: one in input dispatch, one in scheduling. The pipeline is
`pointer → gesture → sketch → commit → schedule → match → render`, and it needs its **two ends and its
throttle** pinned:

1. **Input (`onPointer`)** — one `pointerdown`/`move`/`up` handler owns the canvas. It hit-tests, classifies
   the gesture (**pan · move-point · insert-sweep · delete · append**), and *delegates* pan to the camera.
   Nothing else binds a pointer or click listener. → kills **P1**, **P2**.
2. **Commit (`commitEdit(committed)`)** — the only function that reads the sketch, redraws it, requests a
   match and (if `committed`) records undo. Every gesture ends here; nothing else calls the matcher.
3. **Schedule (`requestMatch`)** — **at most one match in flight and at most one pending; a new request
   REPLACES the pending one.** → kills **P4**, and makes a live drag affordable.

**Re-assertion-site count.** Today input has **N = 2** owners (`map.mjs` pan, `store-app.mjs` append) that
do not know about each other, and commit has **N = 2** (the click listener and the `__match` hook). Both
are **silent** when they disagree — P1 is a wrong point, P4 is a stale route, neither throws. Each new
gesture would add another site to both. The design drives **N → 1 at each end**, so a forgotten
re-assertion becomes impossible rather than merely unlikely.

**Over-unification guard.** Two absorptions to refuse:
- **Do not fold pan/zoom into the sketch model.** The dispatcher *classifies* a drag as pan, then hands it
  to `map.panTo` — one classifier, two owners. Camera state is not sketch state.
- **Do not fold the matched line into the editable-point model.** It is read-only and derived
  (`DESIGN.md` §1). Keeping it separate is the design, not an omission.

**Why the schedule chokepoint is not over-engineering.** A warm match is **545 ms throttled**. A 60 fps
drag emits ~33 commits per second of movement. Queue them and a 2-second drag owes **66 matches ≈ 36 s**;
drop them (today's `busy`) and the route is stale on release. Coalescing to *latest-wins* gives ~2 matches
per second of drag and a guaranteed-correct final one. This is `DESIGN.md` §1's own **two-tier feedback**:
the **rough line and its length follow the finger every frame** (pure JS, free), the **matched route is
lag-tolerant**. The old doc's *"drag re-matches every frame — acceptable"* was written when a server did
the matching; it is false on a phone.

---

## 5. Failure paths (enumerated before coding)

| | failure | disarmed by |
|---|---|---|
| 1 | a pan appends a point (**measured, P1**) | chokepoint 1: a drag past the slop radius is a pan, and a pan never commits |
| 2 | a double-click double-adds (**measured, P2**) | 250 ms / 12 px dedupe in chokepoint 1 — and it is what makes dblclick-delete possible |
| 3 | the rough line sits a device pixel off the map (**measured, P3**) | draw inside the snapped-origin block, beside `drawRoute` — **not** via `onRender` |
| 4 | an edit during a match is dropped → stale route (**measured, P4**) | chokepoint 3: latest-wins pending slot, never a drop |
| 5 | the rough line is baked into the block raster and goes stale on every point move | it is an **overlay**, drawn per frame; it never touches `_drawBase` and never calls `invalidateBlocks()` |
| 6 | a drag queues 33 matches/second | chokepoint 3 + rough-line-only live feedback |
| 7 | insert picks the wrong segment | nearest segment judged in **screen pixels** (what the user saw), not degrees |
| 8 | delete below 2 points | `commitEdit` matches only at `≥ 2`; below that it clears the route and says so — no throw |
| 9 | touch has no dblclick or right-click | tap-select + a **Delete** button (+ `Delete`/`Backspace` on desktop) |
| 10 | a match in flight when the sketch changes blends two routes into `_stretches` | `beginStretches()` already restarts a pass (`map.mjs:553`, gated in `map.test.mjs`); the coalescer must call it per accepted match, and a superseded match's stretches must be discarded by generation number |
| 11 | `map.points` and `sketch` are two copies of one truth (**exists today**: `store-app.mjs:145` rebuilds `map.points` from `sketch` every click, so resetting `map.points` silently does nothing) | one `RoughLayer` owns the ordered list; `map` holds a reference, never a copy |
| 12 | the sketch is lost on a pan because points are stored in screen space | points are `{id, lat, lon}`; screen space exists only inside a gesture |

---

## 6. Steps — each one commit, one observable, gates green

> **E0 is the falsifier and ships first**: it fixes two measured live bugs (P1, P4) while adding **no**
> gesture, so its check is "today's behaviour, minus the defects". E1 is what answers the user's actual
> complaint (you cannot see your sketch), and can follow the same day.

### E0 — the three chokepoints *(no new gesture)* ✅ **DONE**
- **Built.** `browser/rough.mjs`: `RoughLayer` owns `[{id, lat, lon}]` **and all pointer input**
  (`pointerDown/Move/Up`, screen-space and DOM-free so the classifier is unit-testable), `commitEdit`, and
  `KernelQueue` — one job at a time, coalescing per key. The canvas `click`→append left `store-app.mjs`
  and the pan binding left `map.mjs`'s `enableInteraction`; pan is now the explicit `map.dragTo(mouse,
  grab)` the dispatcher calls. `busy`/`again` are gone: **view and match are separate keys on one queue**,
  so neither can swallow the other. `window.__match` was moved onto the queue too — a hook that reaches
  the kernel by a private road cannot catch a scheduling bug.
- **Measured.** P1 pan ⇒ **0** points (and the camera still pans) · P2 double-click ⇒ **1** point ·
  P4 the route ends **15 m** from the last rough point, *was 1417 m*. `tools/match_parity.sh`
  **byte-identical** across all 5 cases / 3 distinct routes; `make test-map` green including every bridge
  probe.
- **Two extra invariants the runtime cannot see**, so they are grepped in `tools/map_render_gate.sh`:
  every pointer/click listener lives in `rough.mjs` (4, one dispatcher), and the app reaches the kernel
  from **exactly 2** places, both inside queued jobs. A second road to either is invisible at runtime until
  the two disagree — which is precisely how P1 and P4 survived two months.
- ⚠ **A note for E1–E6:** `map.points` and the layer's array are now **the same array**. Mutate it in
  place (`push`, `splice`, `length = 0`); re-assigning `map.points` re-opens failure path 11.

### E1 — the sketch is visible *(the original complaint)* ✅ **DONE**
- **Built.** `map.drawRough()`, called in the overlay pass **inside** the snapped-origin block beside
  `drawRoute()` and *above* it (the thing you can grab is the thing on top). Styling ported verbatim from
  the Leaflet client's `styles.css` so the two apps look the same: dashed line `#2b6cff` / width 3 /
  alpha 0.9 / dash `6 7` / round caps, and dots with a 2 px white ring and a soft drop shadow —
  **start `#17b26a` 18 px · mid `#2b6cff` 14 px · finish `#f04438` 18 px**. Roles are positional, so an
  insert or delete re-roles the ends with no bookkeeping. `render()` now reports `_stats.rough`.
- **The seam was FIXED, not doubled.** The plan said to add an overlay hook beside `onRender`. `onRender`
  had **no consumers**, and `map.mjs:12` already advertises it as *"what PLAN-EDIT builds on"* — so the
  honest repair was to move it inside the snapped block rather than leave a documented trap next to a new
  hook. One seam, now correct.
- ⚠ **`renderSnappedDirect` had to learn the same overlays.** It drew route + labels but never the dots,
  so it and `render()` were already producing different pictures — harmless while the sketch was 4-px dots
  drawn only by one of them, and a false "rasterisation difference" in the block-cache gate the moment the
  sketch grew a line. Both paths now draw the same three overlays.
- **Checked.** `map.test.mjs`: `drawRough` sees a **live snapped origin** via `renderSnappedDirect` (the
  one path that snaps without a DOM), the origin is restored afterwards, the `onRender` hook and the sketch
  see the *same* origin, roles are positional, and the sketch draws **above** the route. Browser: the
  sketch's own pixels are isolated — a box on the segment *between* two points is captured, the points are
  hidden, and it is captured again; **3/3 mid-segment samples change**, which only a line can explain.
  (Colour matching was rejected: the route's `#1a73e8` and the sketch's `#2b6cff` are near-neighbours and
  alpha 0.9 over the map shifts both.)
- ✅ **The predicted hash churn did not happen.** §6c/§6d's `917244eb` is **unchanged**, because the parity
  and block captures run before any sketch exists. The comparisons are path-vs-path on identical state, so
  a sketch present would shift both sides equally — the printed value depends on gate ORDER, the verdict
  does not. Nothing to re-record.

### E2 — hit test + insert (tap and sweep) ✅ **DONE**
- **Built.** `RoughLayer.hitTest(x, y)` → `{kind:'point'|'segment', index, d, t}` or null, screen-space,
  priority **point (15 px) → segment (9 px)**, over pure `pointToSegment` / `nearestSegment`. Press on a
  segment inserts at `index+1` **uncommitted**, `pointermove` repositions it live, `pointerup` commits
  **once** — insert-and-position is one gesture and one edit. A plain tap on the line inserts at the press;
  a press on a *point* is inert (reserved for E3) and, critically, does **not** fall through to append.
  A cancelled sweep still commits — its point is on the map either way.
- **The stub was deleted, not filled.** `map.hitTest` returned `null` and `seam` exported it, but hit
  testing decides *which gesture a press is* — it is input classification, so it belongs beside the
  tolerances in `rough.mjs`. Filling in the stub would have left the geometry in one file and the decision
  in another; keeping it would have left a second `hitTest` answering `null` forever in the file the header
  comment points readers at.
- ⚠ **E2 SUBSUMED the P2 dedupe, and E0's port of it had to be removed.** A tap appends a point **at** the
  press, so the second click of a double-click lands within `HIT_POINT_PX` (15) of it and resolves to that
  **point** — and 15 > `DOUBLE_TAP_PX` (12), so the timer could never fire first. It was not merely dead
  but **harmful**: it keyed on *screen* position, which a pan invalidates, so tap → flick → tap-the-same-spot
  inside 250 ms swallowed a legitimate point that no longer had anything under it. P2 is now enforced by
  **priority**, which is stronger (it holds at any delay). **E4's double-click-to-delete needs its own
  detector keyed on the point's `id`, not a screen spot** — the same reason in reverse.
- **Checked.** Unit: `pointToSegment` incl. both clamped ends and a zero-length segment; priority (a press
  satisfying *both* tests resolves to the point); both tolerance boundaries; a one-point sketch has no
  segment; the sweep inserts once, uncommitted, follows the finger, and commits exactly once; a second
  press at the same spot hits the **new point**, so the line cannot be double-inserted; and the
  screen-vs-degrees case — an L-shaped sketch where degrees picks segment 0 and screen picks segment 1, so
  a drift back to degrees fails loudly. Browser: press-on-line + drag ⇒ **ids `5,7,6`** — spliced between
  its neighbours, at the release position.

### E3 — drag a point ✅ **DONE**
- **Built.** A press on a point captures it; `pointermove` moves it and redraws the sketch every frame;
  the matched route trails through the coalescer; `pointerup` commits **once**.
- **The sweep and the drag turned out to be ONE gesture.** E2's insert-then-position and E3's drag differ
  only in whether the point existed beforehand, so they collapsed into a single `move` gesture carrying a
  `created` flag. That flag is not decoration — it decides the release: a press on an existing point that
  **never moved past the slop is not an edit** and must not commit, or it would re-match for nothing and
  (from E6) push an undo step that undoes nothing. A press that *created* a point always commits.
  ⚠ **E4 takes over exactly that do-nothing press** and turns it into a selection.
- **`commitEdit` now uses `requestRender`, not `render`.** A drag emits `pointermove` faster than the
  display refreshes (a 125 Hz mouse against a 60 Hz screen); rendering per *event* draws frames nobody
  sees. In node there is no `requestAnimationFrame` and it falls through to a synchronous render, so the
  unit tier still observes results immediately.
- **Checked.** Unit: every move is a live *uncommitted* edit and the release commits exactly once; a drag
  never changes the point count and never moves the neighbours; a press + slop-sized jitter commits
  **nothing**; a drag starting on a point never pans; dragging the start *past* the other points keeps it
  the start (order is positional — silently re-sorting a trace would re-route the whole sketch); a
  cancelled drag keeps its point and commits. And the coalescer against a slow stub kernel: **24 moves →
  2 matches**, the last one for the final position.
- **Measured in the browser: 20 move events → 6 matches**, and the drawn route is **byte-identical to a
  re-match of the settled sketch** — which is the real anti-staleness check, stronger than "the route
  changed". On a phone the ratio only improves: slower matches coalesce more.

### E4 — delete one point ✅ **DONE**
- **Built.** The do-nothing press E3 reserved now **selects**; a second press on the **same point** inside
  `DOUBLE_CLICK_MS` **deletes** it. Touch gets tap-select + a **Delete** button (`#rough-delete`, bound by
  the layer, not the app — it is an input that mutates the sketch, so it has the same owner as the canvas);
  desktop also gets `Delete`/`Backspace` and `Esc`. The amber selection ring draws from a `selected` flag
  **on the point**: the layer owns what is selected, `map.mjs` owns what selected looks like.
- **Keyed on the point's `id`, never a screen position** — E2's lesson, with a test that can catch its
  return: select a point, **pan 166 px**, press it again at its new position inside the window; it still
  deletes. A screen-keyed detector could not.
- **Selection is not a mutation.** It never reaches `commitEdit` and never re-matches, so "I tapped a point
  to look at it" costs nothing. Only the delete commits — once.
- **Checked.** Unit: select → delete, and it is the pressed point that goes; two presses on *different*
  points never delete; at exactly `DOUBLE_CLICK_MS` it deselects instead; the button appears with a
  selection and hides after; `Esc` clears without deleting; deleting with nothing selected is a no-op, not
  a throw; **down to 1 point and then to 0** commits cleanly and still renders (failure path 8).
  Browser: click selects and reveals the button, double-click deletes and re-matches to **27 route pts**,
  the button drives the same path, and 1 point degrades to *"sketch 1 pt — add ≥2 to route"* with an
  **empty** route.
- ⚠ **The gate had a hidden ordering dependency, now fixed.** E4's assertion failed at first not because
  the delete was broken but because the P1 test deliberately **pans**, so every later gesture test ran
  wherever its predecessors left the map — and a route's length depends on where you drew it. `resetSketch`
  now restores the **camera** as well as the sketch. E3 and E4 also assert the drawn route is
  **byte-identical to a re-match of the settled sketch**, which is location-independent in a way that
  "the route is non-empty" is not.

### E5 — multi-select a range + bulk delete ✅ **DONE**
- **Built.** Selection generalised from E4's single id to a **contiguous range between two anchor ids**:
  tap the first and last point of a stretch and everything between is selected (order-free — either end
  first). A tap once a range exists starts fresh. `deleteSelected` removes the lot as **one** committed
  edit; the survivors at the ends simply *become* the new start/finish, because roles are positional and
  there is no re-roling step to forget. The button counts: *"Delete 3 points"*.
- ⚠ **The bulk delete compacts the array IN PLACE.** `rough.js` could write `this._pts = this._pts.filter(…)`
  because its points were Leaflet markers; here the renderer holds *this exact array* by reference, so
  replacing it would leave `map.points` pointing at the pre-delete sketch — failure path 11, silently and
  only on bulk delete. Both tiers assert the array identity survives.
- ⚠ **The browser gate caught a real bug the unit tier had missed.** `clear()` did not reset the anchors,
  so on the *next* sketch the first tap looked like the second end of a range whose first end no longer
  existed: `selectedIds` found index −1, returned nothing, and **selecting a point silently did nothing**.
  Fixed at the source rather than per call site — `_pruneAnchors()` runs before every read and every
  change, so no mutation can leave a dangling anchor, whichever one left it behind. (E4's browser
  assertions were what failed; the unit tier had only ever exercised `removeId`, which clears explicitly.)
- **Checked.** Unit: the range fills in the point nobody tapped and nothing outside it; tapping last→first
  gives the same range; a tap after a range starts over; bulk delete leaves exactly the outside survivors
  in **one** commit with the selection cleared and **the same array**; the button reads "Delete point" vs
  "Delete 3 points"; `Esc` hides it and deletes nothing; a range down to one point and then to zero; a
  deleted anchor collapses rather than dangling; and the stale-anchor case above, both via `clear()` and by
  emptying the sketch point by point. Browser: five clicks, tap-first + tap-last selects **3**,
  *"Delete 3 points"* removes them, the ends re-role and the route re-matches to **41 pts**.

### E6 — undo / redo ✅ **DONE**
- **Built.** `undo.js` ported as a `History` class the layer **owns**: a per-session snapshot stack where
  `stack[idx]` is the current state, seeded with the empty sketch so the first edit is undoable back to
  nothing. `Ctrl+Z` / `Ctrl+Shift+Z` / `Ctrl+Y`, an `applying` guard so a replay does not record itself,
  and the **"Deleted N · Undo" snackbar** when an edit drops ≥ 2 points.
- **The history hangs off `commitEdit`, which is why nothing had to be wired per gesture.** Every step
  E0–E5 spent effort on "one gesture, one commit", and undo is what that discipline was *for*: a live drag
  frame commits with `committed:false` and adds no history, so a 30-frame drag is **one** undo step — and
  so is the sweep, and so is a bulk delete of three points. Wiring undo externally would have made
  "remember to also record" a per-gesture duty: the N-silent-sites problem the chokepoints exist to kill.
- **A replayed state is the SAME sketch, not a look-alike.** Snapshots carry point **ids**, and `setPoints`
  restores them and advances `_seq` past the highest so a later insert cannot collide. Both the
  double-click detector and the selection anchors key on id, so a restore that invented fresh ones would
  silently break them. It rebuilds the array **in place** — the same shared-array rule as E5.
- **Checked.** Unit: the seed; **8 live drag frames add no history and the release adds exactly one**;
  move → insert → delete then three undos walk back, and undoing everything empties the sketch; a replay
  does not record itself and a fresh edit truncates the redo tail; ids survive a restore and stay unique;
  the sweep and the bulk delete are one step each; the snackbar fires on a bulk delete but **not** on a
  single one; the stack is bounded and drops its oldest state. Browser, with **real keystrokes**: `Ctrl+Z`
  walks 4 → 3 → 2 and `Ctrl+Shift+Z` redoes to 3, re-matching each time and matching a fresh re-match
  exactly; a bulk delete shows *"Deleted 3 · Undo"* and one tap on the snackbar's own button restores all
  five.

### E7 — box select + gates ✅ **DONE**
- **Built.** Shift+drag rubber-band select (desktop). Shift **wins over the hit test**, so a box started on
  the sketch line selects instead of inserting. It selects the contiguous range **spanning** the points
  inside the box — a span, not a set, because the selection model *is* a contiguous range (E5): box-select
  and tap-first/tap-last are the same selection reachable two ways, not two models to keep in step. A box
  containing nothing clears; a sub-`BOX_MIN_PX` shift-*click* leaves the selection alone, so shift is never
  a way to lose the range you just built. The band is a DOM element, not a canvas draw — transient desktop
  chrome has no business in the render path.
- **`matchInsert` / `matchDelete` added to `__perfHooks`, and §2's P5 is now a GATE.** The editor rests on
  insert and delete riding the same incremental path as a move rather than falling back to a cold rebuild;
  that was measured once while designing, and is now re-checked on every gate run — a probe outside a gate
  is a comment. Standing result: **insert 75 ms · delete 84 ms · cold 379 ms** (unthrottled), i.e. ~20% of
  a cold match. The threshold is deliberately loose (< 60% of cold): it catches a structural regression,
  not noise on a loaded box. `cdp_profile.mjs` reports both rows beside warm and cold.
- **Checked.** Unit: the box selects the spanning range; an empty box clears but a stray shift-click does
  not; a box-drag never pans, inserts or appends even when it *starts on the line*; the band shows,
  positions, normalises a backwards drag, and hides; a boxed range bulk-deletes in **one** undo step, and
  selecting by box records **no** history. Browser, with the real SHIFT modifier: shift+drag boxes a
  3-point range, the band appears mid-drag and is hidden after.

### E7 — the closing measurement

`CPU_THROTTLE=4`, medians of 6, **spreads quoted because a profile without them is not a measurement**.
⚠ Taken at load average ~4 with a sibling tree's `rustc` at 145% — the match rows are tight enough to
trust, the `view` row (1.9×) is not.

| | median | spread | |
|---|---|---|---|
| view (kernel) | 64 ms | 1.9× | ⚠ noisy — do not quote |
| match, true cold | 1535 ms | 1.2× | vs **1450** on record |
| match, repeat (nothing changed) | 183 ms | 1.1× | the floor |
| **match, warm (point MOVED)** | **347 ms** | 1.2× | vs **343** on record |
| **match, INSERT an interior point** | **323 ms** | 1.1× | new (E2) |
| **match, DELETE an interior point** | **370 ms** | 1.2× | new (E4) |

**The editor did not move the matcher**: warm 347 against 343 recorded, cold 1535 against 1450, both
inside the noise at this load. And P5 holds at the target device — insert and delete are **20% / 23% of a
cold match**, squarely in the warm band, exactly as the design-time probe claimed.

### E7 — the sketch's own render cost, now measured (`__perfHooks.roughBudget`)

The render-budget row reports `rough 0 ms · 0 drawn` because the profiler's session never draws a sketch —
it proves the row exists, not that the sketch is free. The doc first said drawing it *"cannot plausibly
matter"*; **measuring it said otherwise**, so the claim is retracted and the number recorded.

`CPU_THROTTLE=4`, the `drawRough` overlay amplified ×200 per sample (one draw sits under
`performance.now()`'s ~100 µs clamp — the first cut of this probe was a **blind instrument**: it reported a
40-point sketch costing *less* than a 3-point one, which is impossible and so a reading of the clock, not
the code):

| sketch | overlay | share of a ~27 ms frame | attribution |
|---|---|---|---|
| 0 points | 0 µs | 0% | — |
| 3 points (the demo) | ~11 µs | 0.04% | negligible |
| **40 points (dense)** | **~2.6 ms** | **~10%** | **dots ~74%, line ~23%, shadow within noise** |

So a **realistically dense sketch is ~10% of a frame**, not free — and the cost is the **dots**, ~49 µs
each, not the drop shadow the obvious guess blamed (measuring it is why the guess didn't ship as fact).
It has not hurt anything: the block-cache gate is unmoved and every gesture stays responsive, because the
sketch is an OVERLAY (§7g), redrawn per frame but never baked. The lever, if a 100-point import ever makes
it bite, is the dots — a cheaper marker (no per-dot shadow/stroke state change, or a single batched path)
before the dashed line. `roughBudget` is the gate that would show it. ⚠ Its synthetic path zig-zags harder
than a real drawn route, so the **line** figure is an upper bound; the **dot** figure is honest.
- **Build.** Shift+drag box select (desktop only, least load-bearing). Add `matchInsert` / `matchDelete` to
  `__perfHooks` so §2's P5 becomes a standing measurement. Re-record the PLAN-PERF pixel hashes.
- **Check.** `make test`, `test-native`, `test-wasm`, `test-map` green; `tools/match_parity.sh`
  byte-identical throughout; PLAN-PERF's warm/cold rows re-measured on a **quiet** box.

---

## 7. Test plan — two tiers, and every probe becomes a gate

`CLAUDE.md`: **a probe outside a gate is a comment.** All five §2 probes graduate into the gates below;
none stays a script.

**Tier 1 — `browser/map.test.mjs` (DOM-free, stub canvas, milliseconds).** Everything that is pure logic,
including the branches a browser is bad at reaching:
- point-to-segment distance and hit **priority** (point beats segment beats empty) at several zooms;
- `nearestSegment` in screen space, incl. the degrees-space trap;
- sketch mutations: insert at index, delete, delete-to-1, delete-to-0, role recomputation;
- the **coalescer**: N requests during one in-flight match ⇒ exactly **1** pending, latest wins, generation
  number rejects a superseded match's stretches (failure path 10);
- the **double-tap dedupe** (250 ms / 12 px) as a pure predicate;
- undo stack: only committed edits recorded, replay does not re-record.

**Tier 2 — `browser/cdp_verify_store.mjs` (real Chromium, real `Input.dispatchMouseEvent`).** The gate that
already exists (*"✓ the click path works: 3 clicks → 3 rough points, route 28 pts"*) grows one assertion
per gesture, plus the four regressions as permanent guards:
- **P1** a pan drag adds 0 points · **P2** a double-click adds 1 · **P4** rapid clicks leave a fresh route
  (< 50 m from the last point) · **P3** the overlay hook sees a snapped origin;
- insert-on-segment · drag-a-point · double-click-delete · range bulk-delete · `Ctrl+Z`;
- the drag assertion counts kernel calls, so a regression to per-frame matching **fails** rather than
  merely being slow.

**Tier 3 — unchanged invariants.** `tools/match_parity.sh` must stay byte-identical (this work is pure
presentation; it must not move a route), and `tools/basemap_isolation_gate.sh` must stay PASS.

---

## 8. Out of scope

GPX import/export, elevation, the sync server, draft-save of undo history, goal length, and any change to
the matcher. Each is its own track. **If this work moves a matched route, it has a bug.**

## 9. Definition of done — ✅ **MET (2026-07-23)**

`DESIGN.md` §1's primitive set works on the standalone app: **place · drag · insert (tap + sweep) · remove
(dblclick / select+Delete) · multi-select bulk-delete · undo/redo** — every one flowing through the three
chokepoints, the matched line read-only, the rough line drawn from the snapped origin, routes byte-identical
to before, and each of the five §2 probes running inside a gate.

Gates green at E7: `make test` · `test-native` · `test-wasm` · `test-map` · `tools/match_parity.sh`
(byte-identical across all 5 cases / 3 distinct routes, every step).

**What the design got wrong, kept because the corrections are the useful part:**

| the plan said | what building it showed |
|---|---|
| add an overlay hook beside `onRender` | `onRender` had **no consumers** and was itself the bug — **fix** the seam, do not double it (E1) |
| fill in `map.hitTest` | hit testing classifies **input**; the stub was deleted and it was built beside the tolerances (E2) |
| port rough.js's 250 ms tap dedupe | E2's hit **priority** subsumed it, and screen-keyed it was **harmful** across a pan — removed (E2) |
| the pixel hashes will need re-recording | they **did not change** — the captures precede any sketch (E1) |
| E2 and E3 are separate gestures | they are **one** gesture differing by a `created` flag (E3) |

**And three bugs the work uncovered that predate it** — all now standing assertions: a **pan appended a
spurious point** (P1), a **click during a match was dropped** leaving a route 1417 m stale (P4), and
`renderSnappedDirect` drew **different overlays** than `render` (E1).

## 10. What is NOT here

Out of scope by §8 and still open: GPX import/export, elevation, the sync server, goal length, and
**draft-save of the undo history** (`DESIGN.md` §10 — the history is per-session and ephemeral by design;
persisting it is its own track). `History.exportHistory`/`importHistory` from `undo.js` were deliberately
**not** ported, because nothing consumes them yet.

---

# E8–E9 — the route as an object, and the sketch that outlives the session

*Moved here from `PLAN-LAYERS.md` §5b/§5c (2026-08-03). They were designed there because they were asked
for alongside the layer work; they belong with the editor that owns the sketch and its output.*
**Both shipped 2026-08-02** — see the commits `feat(app): the route says how long it is…` and
`feat(app): the sketch you drew survives a reload…`.

## E8 — the route as an object you can read and take away

Two asks, one theme, and both are **smaller than they look because the work is already done** — which is
the finding, and the reason this § is short rather than protocol-heavy.

**The distance already exists and is already on screen — as kernel debug text.** `emit_route`
(`map_kernel.loft:312`) prints `SUMMARY ways=N route_pts=M len=X.Xm profile=P` for *every* match,
including the streamed session path, and `len` is `path_length_m` — loft's geodesic length over the
matched geometry, not a browser approximation of it. The app then does `hud.textContent = sum`
(`store-app.mjs:555`), so the user is shown the raw line. Nothing needs computing; the distance needs
**presenting**: metres → `8.2 km`, in its own element, cleared when the route is.

⚠ **Do not recompute it in JS.** A haversine over `map.route` would be a second answer to a question
loft already answers, and the two would drift the moment either changes — the shape this repo has paid
for repeatedly (six copies of one ladder). The kernel's number is the number; JS parses and formats it.

**GPX is already written — in loft, for the client that had a server.** `routing_kernel.loft:2185`
`gpx_export(points, elevs, name)` is the format of record, and `server/server.loft:329` serves it over
the websocket. The deployed app has **no server**, so the old path (`gpx.js` → `ws.requestExport`) cannot
be reached at all. The route is already in the browser (`map.route`), so the export is a **document, not
a request**: build the same GPX 1.1 document JS-side and hand it to a `Blob` download.

* **No `<ele>`.** `gpx_export` omits the element when the elevation is `ELEV_NONE`, and the serverless app
  has no elevation source — so it takes that branch for every point, which is a *shape the format already
  defines* rather than a variant of it.
* **The two writers must agree**, and the gate is a comparison, not a promise: same points in → same
  document out as `gpx_export`, modulo the elevation branch.
* **Import is not in this step.** `gpx.js`'s reader needs `clean_track`/`retrace_m` from the kernel
  (`server.loft:332`), which is a kernel command, not a DOM change. Named here so it is a decision, not an
  omission.

**Where the code goes** — the pure half in `map.mjs` (`formatDistance`, `routeDistanceM`, `routeGpx`),
unit-tested in `map.test.mjs`; the DOM half in `store-app.mjs`. The browser assert belongs in
`cdp_verify_store.mjs`, beside the match it already drives: **after a match, the bar reads a distance and
the GPX document holds one `<trkpt>` per route point.**

---

## E9 — the sketch survives, because the session does not always

**Reported from the live site:** a route was drawn, the page was reloaded, and the points were gone — and
the kernel had stopped answering in that same session, so there was no way to draw them again either.
Two faults, and they compose into "no way to progress": one destroyed the work, the other removed the
means to redo it.

**What is saved is the points the USER PLACED, not the matched route.** The sketch is the work; the route
is derived from it. Restoring the sketch re-matches and gives back an editable sketch; restoring the
route would give back a line you can look at and cannot edit — and if the two ever disagreed, the derived
one would be the lie. (Being able to export a route the kernel can no longer produce is a *separate*
want; it is not this one, and conflating them is how the wrong thing gets stored.)

| | |
|---|---|
| **key** | `routing.sketch.v1` — one record, overwritten. A recovery net, not a document store |
| **cadence** | one write per **10 s**, **leading and trailing** — leading so the first point is protected the instant it exists, trailing so the last state of a burst is what lands |
| **also flushed on** | `pagehide` (reload, navigation, close) and `visibilitychange`→hidden (a phone switching away, where a tab is discarded without another event) |
| **restored** | after the first view, before `ready` — `setPoints` commits, which posts a match, and a match queued *ahead* of the first view would make the app's first act a corridor read for a route nobody is looking at yet |
| **cap** | 5 000 points (~150 kB); beyond it the save is **refused, not truncated** — half a sketch restored as if whole is worse than none |

⚠ **A reader of persisted state must treat it as hostile**, the same rule `cameraFromHash` is written
under: a corrupt, truncated, hand-edited or future-version record degrades to *no sketch*, never to a
boot at NaN. A malformed *entry* condemns the whole record, because a sketch missing its 4th point is a
**different sketch**, silently.

⚠ **This re-opens the trap the camera comment closed, and it is closed differently.** `store-app.mjs`
says the camera rides the URL rather than localStorage partly because every gate's chromium reuses a
persistent `--user-data-dir`, so saved state leaks from one run into the next — and it names the cure's
weak point: *"staying deterministic would have meant clearing storage in all seven, with the eighth
forgetting to."* A leaked sketch is not cosmetic here: it re-matches at boot, which moves the range-read
and match counters other gates assert on. So every CDP driver clears local storage before it navigates,
and **`map_render_gate` fails if one does not** — the eighth-forgetting case is closed by a check rather
than by discipline. That check is the load-bearing part of this section.

**What this does NOT do.** The kernel dying mid-session is a real fault and is *not* fixed here — this
makes it **survivable** (reload, and your points are back), not absent. Chasing it needs what the session
that hit it saw: a `kernel job "…" failed` line, a wasm trap, or a stalled range fetch.

---
