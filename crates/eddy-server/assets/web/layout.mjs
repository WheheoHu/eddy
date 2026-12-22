// Pure three-pane layout, sinking/sliding geometry, and trackpad wheel
// gesture state machine — mirrors apple/Eddy/ThreePane/PaneLayout.swift,
// PaneContainer.swift, ThreePaneView.swift, and ReaderGestures.swift.
// Kept DOM-free so standalone JavaScriptCore (`jsc`) can unit-test it.

export const SIDEBAR_WIDTH = 240;
export const DEFAULT_LIST_WIDTH = 360;
export const MIN_LIST_WIDTH = 300;
export const MAX_LIST_WIDTH = 480;
export const READER_WIDTH = 576;
export const SLACK = 16;

export const SWIPE_COMMIT = 90;
export const TOUCH_SWIPE_COMMIT = 72;
export const PULL_THRESHOLD = 180;
export const TOUCH_PULL_THRESHOLD = 130;
const TOUCH_HOLD_MS = 180;
const TOUCH_PULL_SLOP = 4;
export const SWIPE_IDLE_MS = 140;
export const PULL_IDLE_MS = 480;
export const SINK_DEPTH = 0.06;
export const PANEL_RADIUS = 8;

const RETRACT_CANCEL_PX = 12;
const SWIPE_RETRACT_CANCEL_PX = 12;

export const TIER_RANK = {
  narrowest: 0,
  narrow: 1,
  medium: 2,
  wide: 3,
};

export const TIER_FLOOR = {
  wide: SIDEBAR_WIDTH + DEFAULT_LIST_WIDTH + READER_WIDTH + 4, // 1180
  medium: DEFAULT_LIST_WIDTH + READER_WIDTH + 4, // 940
  narrow: SIDEBAR_WIDTH + DEFAULT_LIST_WIDTH + 100, // 700
  narrowest: 0,
};

export function clampListWidth(width) {
  const n = Number(width);
  if (!Number.isFinite(n)) return DEFAULT_LIST_WIDTH;
  return Math.min(MAX_LIST_WIDTH, Math.max(MIN_LIST_WIDTH, Math.round(n)));
}

/**
 * Width of the sidebar column: desktop/tablet tiers use the standard 240px,
 * while phone (`narrowest`) widens the slide-over drawer to ~82% of viewport
 * width (268..320px) so subscription titles have comfortable breathing room.
 */
export function sidebarWidthFor(tier, vw) {
  if (tier === "narrowest") {
    return Math.min(320, Math.max(268, Math.round((Number(vw) || 390) * 0.82)));
  }
  return SIDEBAR_WIDTH;
}

/**
 * Returns the PaneTier for a viewport `width` given `currentTier`,
 * keeping short touch screens on the phone track in landscape. Only
 * desktop column changes use hysteresis. The phone boundary also changes
 * toolbar placement, gestures and navigation history.
 */
export function tierAt(width, currentTier = "wide", shortEdge = Infinity, coarsePointer = false) {
  if (width <= TIER_FLOOR.narrow || (coarsePointer && shortEdge <= 500 && width <= 1024)) {
    return "narrowest";
  }
  const curRank = TIER_RANK[currentTier] ?? TIER_RANK.wide;
  for (const tier of ["wide", "medium"]) {
    const threshold =
      TIER_FLOOR[tier] - (curRank >= TIER_RANK[tier] ? SLACK : 0);
    if (width >= threshold) return tier;
  }
  return "narrow";
}

/**
 * Adjusts `place` when the viewport crosses from `prevTier` to `nextTier`
 * (matches ThreePaneView.fit).
 */
export function fitTier(prevTier, nextTier, place, canRead) {
  if (prevTier === nextTier) return place;
  if (
    (TIER_RANK[prevTier] ?? 0) >= TIER_RANK.medium &&
    (TIER_RANK[nextTier] ?? 0) <= TIER_RANK.narrow
  ) {
    return canRead ? "reader" : "list";
  }
  if (nextTier === "medium" && place === "sidebar") {
    return "list";
  }
  return place;
}

function baseState(tier, rawPlace, sidebarOpen, canRead, clampedList, vw) {
  const effPlace = rawPlace === "reader" && !canRead ? "list" : rawPlace;
  const sideW = sidebarWidthFor(tier, vw);
  const colW =
    tier === "narrow" ? Math.min(clampedList, DEFAULT_LIST_WIDTH) : clampedList;

  const sidebarShown =
    tier === "wide"
      ? Boolean(sidebarOpen)
      : tier === "narrow"
        ? effPlace !== "reader"
        : effPlace === "sidebar";

  const listShown =
    tier === "wide" || tier === "medium"
      ? true
      : tier === "narrow"
        ? effPlace !== "reader"
        : effPlace === "list";

  const readerShown =
    tier === "wide"
      ? true
      : tier === "medium"
        ? effPlace !== "sidebar"
        : effPlace === "reader";

  const listSunk = tier === "narrowest" && effPlace === "sidebar";
  const readerSunk = !readerShown;

  const leading =
    tier === "wide"
      ? sidebarOpen
        ? "sidebar"
        : "list"
      : tier === "medium"
        ? effPlace === "sidebar"
          ? "sidebar"
          : "list"
        : tier === "narrow"
          ? effPlace === "reader"
            ? "reader"
            : "sidebar"
          : effPlace;

  const leadingTravel = tier === "narrow" ? sideW + colW : sideW;

  const listSlot =
    tier === "wide"
      ? sidebarOpen
        ? 1
        : 0
      : tier === "medium"
        ? effPlace === "sidebar"
          ? 1
          : 0
        : tier === "narrow"
          ? effPlace === "reader"
            ? -1
            : 0
          : effPlace === "sidebar"
            ? 1
            : effPlace === "reader"
              ? -1
              : 0;

  const sidebarX = sidebarShown ? 0 : -(leadingTravel + 1);
  const listBase = tier === "narrow" ? sideW : 0;
  const listWidthPx = tier === "narrowest" ? vw : colW;
  const listNegTravel = tier === "narrowest" ? vw : leadingTravel;
  const listOffset =
    listSlot > 0 ? sideW : listSlot < 0 ? -(listNegTravel + 1) : 0;
  const listX = listBase + listOffset;

  const readerLeft =
    tier === "wide"
      ? (sidebarOpen ? sideW : 0) + colW
      : tier === "medium"
        ? colW
        : 0;
  const readerWidthPx = Math.max(320, vw - readerLeft);

  const coverTravel =
    tier === "narrow"
      ? sideW + colW
      : tier === "narrowest"
        ? vw
        : sideW;

  return {
    effPlace,
    sideW,
    colW,
    sidebarShown,
    listShown,
    readerShown,
    listSunk,
    readerSunk,
    leading,
    leadingTravel,
    listSlot,
    sidebarX,
    listX,
    listWidthPx,
    readerLeft,
    readerWidthPx,
    coverTravel,
  };
}

function stepToward(from, to, distance) {
  if (from === to) return from;
  const delta = to - from;
  const step = Math.min(Math.max(0, distance), Math.abs(delta));
  return from + (delta > 0 ? step : -step);
}

/**
 * Computes exact pixel positions, widths, sinking scale/radius/scrim,
 * shadows, dismissal targets, and resize-handle placement for all three
 * columns — both at rest and mid-drag.
 */
export function computePaneLayout(params, drag = null) {
  const tier = params.tier || "wide";
  const place = params.place || "list";
  const sidebarOpen = params.sidebarOpen !== false;
  const canRead = Boolean(params.canRead);
  const clampedList = clampListWidth(params.listWidth ?? DEFAULT_LIST_WIDTH);
  const vw = Math.max(320, Number(params.viewportWidth) || 1280);

  const rest = baseState(tier, place, sidebarOpen, canRead, clampedList, vw);

  let sidebarX = rest.sidebarX;
  let listX = rest.listX;
  let readerLeft = rest.readerLeft;
  let readerWidthPx = rest.readerWidthPx;
  let readerSink = rest.readerSunk ? 1 : 0;
  let listSink = rest.listSunk ? 1 : 0;

  const activeDrag = drag && drag.distance > 0 ? drag : null;
  if (activeDrag) {
    const dest =
      activeDrag.kind === "wide-sidebar"
        ? baseState(
            tier,
            place,
            Boolean(activeDrag.sidebarOpen),
            canRead,
            clampedList,
            vw
          )
        : baseState(
            tier,
            activeDrag.place,
            sidebarOpen,
            canRead,
            clampedList,
            vw
          );

    const dist = Math.max(0, Number(activeDrag.distance) || 0);
    sidebarX = stepToward(rest.sidebarX, dest.sidebarX, dist);
    listX = stepToward(rest.listX, dest.listX, dist);

    if (tier === "wide" && activeDrag.kind === "wide-sidebar") {
      const moved = Math.min(dist / SIDEBAR_WIDTH, 1);
      readerLeft = rest.readerLeft + (dest.readerLeft - rest.readerLeft) * moved;
      readerWidthPx = Math.max(320, vw - readerLeft);
    }

    if (dest.readerSunk !== rest.readerSunk) {
      const travel = Math.max(1, rest.coverTravel);
      const moved = Math.min(dist / travel, 1);
      readerSink = rest.readerSunk ? 1 - moved : moved;
    }

    if (dest.listSunk !== rest.listSunk) {
      const moved = Math.min(dist / rest.sideW, 1);
      listSink = rest.listSunk ? 1 - moved : moved;
    }
  }

  const dismissal =
    tier === "medium" && rest.effPlace === "sidebar"
      ? "list"
      : tier === "narrow" && rest.effPlace !== "reader" && canRead
        ? "reader"
        : tier === "narrowest" && rest.effPlace === "sidebar"
          ? "list"
          : null;

  return {
    tier,
    place: rest.effPlace,
    leading: rest.leading,
    sidebarShown: rest.sidebarShown,
    listShown: rest.listShown,
    readerShown: rest.readerShown,
    listSunk: rest.listSunk,
    listLeadsOn: (tier === "narrow" || tier === "narrowest") && rest.listShown,
    dismissal,
    sidebar: {
      x: sidebarX,
      width: rest.sideW,
      shadowAlpha: Number((0.14 * listSink).toFixed(4)),
      interactive: rest.sidebarShown,
    },
    list: {
      x: listX,
      width: rest.listWidthPx,
      scale: Number((1 - SINK_DEPTH * listSink).toFixed(5)),
      radius: Number((PANEL_RADIUS * listSink).toFixed(3)),
      scrim: Number(listSink.toFixed(4)),
      shadowAlpha:
        tier === "medium" || tier === "narrow"
          ? Number((0.14 * readerSink).toFixed(4))
          : 0,
      interactive: rest.listShown,
    },
    reader: {
      left: readerLeft,
      width: readerWidthPx,
      scale: Number((1 - SINK_DEPTH * readerSink).toFixed(5)),
      radius: Number((PANEL_RADIUS * readerSink).toFixed(3)),
      scrim: Number(readerSink.toFixed(4)),
      opacity: listSink >= 0.98 ? 0 : 1,
      interactive: rest.readerShown,
    },
    resizeHandle: {
      visible:
        (tier === "wide" || tier === "medium") &&
        rest.readerShown &&
        !activeDrag,
      x: readerLeft - 4,
    },
  };
}

/**
 * Resolves where a sideways swipe (`fingers`: "left" | "right") leads
 * from the current layout state, or `null` if no slide applies.
 */
export function resolveSwipeTarget(params, fingers, pointerX = 0) {
  const tier = params.tier || "wide";
  const sidebarOpen = params.sidebarOpen !== false;
  const canRead = Boolean(params.canRead);
  const effPlace =
    params.place === "reader" && !canRead ? "list" : params.place || "list";
  const clampedList = clampListWidth(params.listWidth ?? DEFAULT_LIST_WIDTH);
  const vw = Math.max(320, Number(params.viewportWidth) || 1280);

  if (tier === "wide") {
    if (
      fingers === "left" &&
      sidebarOpen &&
      pointerX <= SIDEBAR_WIDTH + clampedList
    ) {
      return {
        kind: "wide-sidebar",
        sidebarOpen: false,
        travel: SIDEBAR_WIDTH,
        commit: SWIPE_COMMIT,
      };
    }
    if (fingers === "right" && !sidebarOpen && pointerX <= clampedList) {
      return {
        kind: "wide-sidebar",
        sidebarOpen: true,
        travel: SIDEBAR_WIDTH,
        commit: SWIPE_COMMIT,
      };
    }
    return null;
  }

  if (tier === "medium") {
    if (fingers === "right" && effPlace !== "sidebar") {
      return {
        kind: "place",
        place: "sidebar",
        travel: SIDEBAR_WIDTH,
        commit: SWIPE_COMMIT,
      };
    }
    if (fingers === "left" && effPlace === "sidebar") {
      return {
        kind: "place",
        place: "list",
        travel: SIDEBAR_WIDTH,
        commit: SWIPE_COMMIT,
      };
    }
    return null;
  }

  if (tier === "narrow") {
    const colW = Math.min(clampedList, DEFAULT_LIST_WIDTH);
    if (fingers === "right" && effPlace === "reader") {
      return {
        kind: "place",
        place: "list",
        travel: SIDEBAR_WIDTH + colW,
        commit: SWIPE_COMMIT,
      };
    }
    if (fingers === "left" && effPlace !== "reader" && canRead) {
      return {
        kind: "place",
        place: "reader",
        travel: SIDEBAR_WIDTH + colW,
        commit: SWIPE_COMMIT,
      };
    }
    return null;
  }

  // narrowest
  const phoneSideW = sidebarWidthFor("narrowest", vw);
  if (fingers === "right") {
    if (effPlace === "reader") {
      return {
        kind: "place",
        place: "list",
        travel: vw,
        commit: SWIPE_COMMIT,
      };
    }
    if (effPlace === "list") {
      return {
        kind: "place",
        place: "sidebar",
        travel: phoneSideW,
        commit: SWIPE_COMMIT,
      };
    }
    return null;
  }

  if (fingers === "left") {
    if (effPlace === "sidebar") {
      return {
        kind: "place",
        place: "list",
        travel: phoneSideW,
        commit: SWIPE_COMMIT,
      };
    }
    if (effPlace === "list" && canRead) {
      return {
        kind: "place",
        place: "reader",
        travel: vw,
        commit: SWIPE_COMMIT,
      };
    }
  }
  return null;
}

// The list has no earlier history entry on a phone. Its left edge belongs
// to the sidebar. Leave the other edges available to browser navigation.
export function resolveTouchSwipeTarget(params, fingers, startX) {
  const fromList = params.tier === "narrowest" && params.place === "list";
  if (startX < 22 && !(fromList && fingers === "right")) return null;
  if (startX > params.viewportWidth - 22) return null;
  const target = resolveSwipeTarget(params, fingers, startX);
  return target && { ...target, commit: TOUCH_SWIPE_COMMIT };
}

// A fresh finger contact, unlike a wheel event, cannot be momentum.
// Snapshot the edges at touchstart so scrolling into an edge never turns
// the page on that same drag. Allow for rounding and Safari overscroll.
export function touchReaderEdges({ scrollTop, scrollHeight, clientHeight }) {
  return {
    top: scrollTop <= 2,
    bottom: scrollHeight - clientHeight - scrollTop <= 2,
  };
}

export function resolveTouchPull(edges, dx, dy) {
  if (!edges || Math.abs(dx) > Math.abs(dy)) return null;
  if (dy < 0 && edges.bottom) return "next";
  if (dy > 0 && edges.top) return "previous";
  return null;
}

// Distance fills the first 70%. Once across the threshold, continuing
// outward keeps the same clock running for the remaining 30%.
export function touchPullStatus(pull, distance, now) {
  pull.peak = Math.max(pull.peak || 0, distance);
  const crossed = pull.peak >= TOUCH_PULL_THRESHOLD;
  // Ignore small finger movements near the threshold. A deliberate
  // reversal cancels this contact, even if the finger moves out again.
  if (pull.peak - distance >= RETRACT_CANCEL_PX ||
      (crossed && distance < TOUCH_PULL_THRESHOLD - TOUCH_PULL_SLOP)) {
    pull.retracted = true;
  }
  if (pull.retracted) {
    return { holding: false, armed: false, cancelled: true, fillProgress: 0 };
  }
  if (!crossed) {
    return { holding: false, armed: false, fillProgress: 0.7 * pull.peak / TOUCH_PULL_THRESHOLD };
  }
  pull.since ??= now;
  const fraction = Math.min(1, (now - pull.since) / TOUCH_HOLD_MS);
  return { holding: fraction < 1, armed: fraction === 1, fillProgress: 0.7 + 0.3 * fraction };
}

// Reader blocks are laid out in document order. Saving progress on a page
// turn at the end of a long article shouldn't measure every preceding block.
export function firstVisibleBlock(blocks, top) {
  let lo = 0;
  let hi = blocks.length - 1;
  while (lo < hi) {
    const mid = Math.floor((lo + hi) / 2);
    if (blocks[mid].getBoundingClientRect().bottom > top) hi = mid;
    else lo = mid + 1;
  }
  return blocks[lo];
}

// Read the old column geometry before changing its explicit width. Preserve
// the paragraph (or list row) and the fraction already above the reading edge.
export function holdScroll(scroller, blocks, wasAtEnd = false) {
  if (scroller.hidden || scroller.scrollTop <= 0 || !blocks.length) return null;
  if (wasAtEnd || scroller.scrollHeight - scroller.scrollTop - scroller.clientHeight < 1) {
    return () => { scroller.scrollTop = scroller.scrollHeight; };
  }
  const edge = () => scroller.getBoundingClientRect().top + 12;
  const block = firstVisibleBlock(blocks, edge());
  const before = block.getBoundingClientRect();
  if (!before.height) return null;
  const offset = edge() - before.top;
  return () => {
    const after = block.getBoundingClientRect();
    const scale = scroller.getBoundingClientRect().height / scroller.offsetHeight;
    if (after.height && scale) {
      const next = offset > 0 ? offset * after.height / before.height : offset;
      scroller.scrollTop += (after.top + next - edge()) / scale;
    }
  };
}

/**
 * Rubber-band displacement for top/bottom edge pull in the reader
 * (ported from GestureContainer.travel in ReaderGestures.swift).
 */
export function edgePullTravel(progress) {
  const full = 116;
  const p = Math.max(0, Number(progress) || 0);
  return p <= 1 ? p * full : full + 48 * (1 - 1 / (1 + (p - 1) * 2));
}

/**
 * Pure two-finger trackpad wheel gesture classifier and momentum absorber.
 * Returns `true` from `onWheel` when the event is claimed by a gesture (so
 * the caller should call `event.preventDefault()`).
 */
export function createWheelTracker(handlers) {
  let mode = "idle"; // "idle" | "swipe" | "pull" | "passthrough"
  let absorbing = false;
  let lastEventTime = 0;
  let lastAbsDelta = 0;

  let classifyX = 0;
  let classifyY = 0;
  let lastClassifyTime = 0;
  let startedAtTop = false;
  let startedAtBottom = false;

  let swipeFingers = null;
  let swipeTarget = null;
  let pullDirection = null;
  let distance = 0;
  let maxDistance = 0;
  let retracted = false;
  let peakStep = 0;
  let prevAbsStep = 0;
  let strictDecayCount = 0;

  function resetGesture() {
    mode = "idle";
    classifyX = 0;
    classifyY = 0;
    startedAtTop = false;
    startedAtBottom = false;
    swipeFingers = null;
    swipeTarget = null;
    pullDirection = null;
    distance = 0;
    maxDistance = 0;
    retracted = false;
    peakStep = 0;
    prevAbsStep = 0;
    strictDecayCount = 0;
  }

  function enterAbsorbing(now, absStep) {
    resetGesture();
    absorbing = true;
    lastEventTime = now;
    lastAbsDelta = absStep;
  }

  function normalize(ev) {
    const scale =
      ev.deltaMode === 1 ? 16 : ev.deltaMode === 2 ? 400 : 1;
    return {
      dx: (Number(ev.deltaX) || 0) * scale,
      dy: (Number(ev.deltaY) || 0) * scale,
    };
  }

  return {
    onWheel(ev) {
      if (ev.ctrlKey) return false;
      const now = Number(ev.now) || 0;
      const { dx, dy } = normalize(ev);
      if (dx === 0 && dy === 0) return false;
      const mag = Math.max(Math.abs(dx), Math.abs(dy));

      // Momentum absorption after a completed gesture: suppress decaying
      // inertial tail, but unlock immediately on an idle gap or sharp spike.
      if (absorbing) {
        if (now - lastEventTime > 95 || mag > lastAbsDelta * 1.8 + 6) {
          absorbing = false;
        } else {
          lastEventTime = now;
          lastAbsDelta = Math.min(lastAbsDelta, mag);
          return true;
        }
      }

      if (mode === "passthrough") {
        if (now - lastEventTime > 160) {
          resetGesture();
        } else {
          lastEventTime = now;
          return false;
        }
      }

      const rightward = -dx;

      if (mode === "idle") {
        const freshBurst =
          (classifyX === 0 && classifyY === 0) || now - lastClassifyTime > 160;
        if (freshBurst) {
          classifyX = 0;
          classifyY = 0;
          const settled = ev.settledAtEdge !== false;
          startedAtTop = Boolean(ev.inReader && ev.atTop && settled);
          startedAtBottom = Boolean(ev.inReader && ev.atBottom && settled);
        }
        lastClassifyTime = now;
        lastEventTime = now;
        classifyX += rightward;
        classifyY += dy;

        if (Math.abs(classifyX) + Math.abs(classifyY) <= 8) {
          return false;
        }

        if (Math.abs(classifyX) > 1.75 * Math.abs(classifyY)) {
          const fingers = classifyX > 0 ? "right" : "left";
          const target = handlers.getSwipeTarget
            ? handlers.getSwipeTarget(fingers, ev.pointerX || 0)
            : null;
          if (!target) {
            mode = "passthrough";
            return false;
          }
          mode = "swipe";
          swipeFingers = fingers;
          swipeTarget = target;
          distance = Math.abs(classifyX);
          maxDistance = distance;
          retracted = false;
          peakStep = Math.abs(rightward);
          prevAbsStep = Math.abs(rightward);
          strictDecayCount = 0;
          if (handlers.onSwipeMove) handlers.onSwipeMove(target, distance);
          return true;
        }

        // Vertical dominant: only start an edge pull if the burst began
        // already settled at the edge (scrolling into the bottom never pulls).
        if (ev.inReader) {
          if (dy < 0 && startedAtTop && ev.atTop && ev.canPullPrev) {
            mode = "pull";
            pullDirection = "previous";
            distance = Math.abs(dy);
            maxDistance = distance;
            retracted = false;
            peakStep = Math.abs(dy);
            prevAbsStep = Math.abs(dy);
            strictDecayCount = 0;
            const progress = distance / PULL_THRESHOLD;
            if (handlers.onPullMove) {
              handlers.onPullMove({
                direction: pullDirection,
                progress,
                armed: progress >= 1,
                retracted: false,
              });
            }
            return true;
          }
          if (dy > 0 && startedAtBottom && ev.atBottom && ev.canPullNext) {
            mode = "pull";
            pullDirection = "next";
            distance = Math.abs(dy);
            maxDistance = distance;
            retracted = false;
            peakStep = Math.abs(dy);
            prevAbsStep = Math.abs(dy);
            strictDecayCount = 0;
            const progress = distance / PULL_THRESHOLD;
            if (handlers.onPullMove) {
              handlers.onPullMove({
                direction: pullDirection,
                progress,
                armed: progress >= 1,
                retracted: false,
              });
            }
            return true;
          }
        }

        mode = "passthrough";
        return false;
      }

      lastEventTime = now;

      if (mode === "swipe") {
        const step = swipeFingers === "right" ? rightward : -rightward;
        if (step < 0) {
          distance += step;
          strictDecayCount = 0;
          if (distance <= 0) {
            const tgt = swipeTarget;
            resetGesture();
            if (handlers.onSwipeEnd) handlers.onSwipeEnd(tgt, false);
            return false;
          }
          if (maxDistance - distance >= SWIPE_RETRACT_CANCEL_PX) {
            retracted = true;
          }
        } else if (step > 0) {
          if (step > peakStep) peakStep = step;
          if (prevAbsStep > 0 && step < prevAbsStep * 0.94) {
            strictDecayCount++;
          } else if (step >= prevAbsStep * 0.98) {
            strictDecayCount = 0;
          }
          distance += step;
          if (distance > maxDistance) {
            maxDistance = distance;
            retracted = false;
          }
        }
        prevAbsStep = Math.abs(step);

        if (handlers.onSwipeMove) handlers.onSwipeMove(swipeTarget, distance);

        if (
          !retracted &&
          distance >= swipeTarget.commit &&
          ((peakStep >= 22 && strictDecayCount >= 4) ||
            distance >= swipeTarget.travel * 0.94)
        ) {
          const tgt = swipeTarget;
          enterAbsorbing(now, mag);
          if (handlers.onSwipeEnd) handlers.onSwipeEnd(tgt, true);
        }
        return true;
      }

      if (mode === "pull") {
        const step = pullDirection === "next" ? dy : -dy;
        if (step < 0) {
          distance = Math.max(0, distance + step);
          strictDecayCount = 0;
          if (distance <= 0) {
            const dir = pullDirection;
            resetGesture();
            if (handlers.onPullEnd) handlers.onPullEnd(dir, false);
            return false;
          }
          if (maxDistance - distance >= RETRACT_CANCEL_PX) {
            retracted = true;
          }
        } else if (step > 0) {
          if (step > peakStep) peakStep = step;
          if (prevAbsStep > 0 && step < prevAbsStep * 0.94) {
            strictDecayCount++;
          } else if (step >= prevAbsStep * 0.98) {
            strictDecayCount = 0;
          }
          // Only attenuate long strictly-decaying OS inertia after a brisk flick
          // that fell short of threshold; slow & normal human drags track 1:1.
          const isPostFlickCoast =
            peakStep >= 28 && strictDecayCount >= 5 && distance < PULL_THRESHOLD;
          distance += isPostFlickCoast ? step * 0.2 : step;
          if (distance > maxDistance) {
            maxDistance = distance;
            retracted = false;
          }
        }
        prevAbsStep = Math.abs(step);

        const progress = distance / PULL_THRESHOLD;
        const armed = progress >= 1 && !retracted;
        if (handlers.onPullMove) {
          handlers.onPullMove({
            direction: pullDirection,
            progress,
            armed,
            retracted,
          });
        }

        // Fast-flick release past threshold: 5 strictly decaying OS inertia
        // frames confirm fingers lifted; commit and swallow leftover inertia.
        if (
          !retracted &&
          distance >= PULL_THRESHOLD &&
          peakStep >= 28 &&
          strictDecayCount >= 5
        ) {
          const dir = pullDirection;
          enterAbsorbing(now, mag);
          if (handlers.onPullEnd) handlers.onPullEnd(dir, true);
        }
        return true;
      }

      return false;
    },

    idleDelayMs() {
      return mode === "pull" ? PULL_IDLE_MS : SWIPE_IDLE_MS;
    },

    onIdle(now) {
      const t = Number(now) || 0;
      if (absorbing && t - lastEventTime >= 95) {
        absorbing = false;
      }
      if (mode === "swipe") {
        const tgt = swipeTarget;
        const committed = !retracted && distance >= tgt.commit;
        resetGesture();
        if (handlers.onSwipeEnd) handlers.onSwipeEnd(tgt, committed);
      } else if (mode === "pull") {
        const dir = pullDirection;
        const committed = !retracted && distance >= PULL_THRESHOLD;
        resetGesture();
        if (handlers.onPullEnd) handlers.onPullEnd(dir, committed);
      } else if (mode === "passthrough") {
        resetGesture();
      }
    },

    cancel() {
      if (mode === "swipe") {
        const tgt = swipeTarget;
        resetGesture();
        if (handlers.onSwipeEnd) handlers.onSwipeEnd(tgt, false);
      } else if (mode === "pull") {
        const dir = pullDirection;
        resetGesture();
        if (handlers.onPullEnd) handlers.onPullEnd(dir, false);
      } else {
        resetGesture();
      }
      absorbing = false;
    },
  };
}
