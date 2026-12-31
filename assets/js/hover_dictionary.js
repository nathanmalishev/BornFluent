// Instant desktop hover dictionary for the story reader.
//
// The server pre-renders one hidden <div data-dictionary-card="..."> per
// unique word. On hover/focus we clone the matching node into a single
// fixed-position popover — no network request, no JSON parsing, no LiveView
// roundtrip. Clicking the word still triggers the normal URL-backed word sheet.
// Always use cloneNode on server-escaped DOM; never switch to innerHTML.

const SHOW_DELAY_MS = 55;
const HIDE_DELAY_MS = 140;

export const HoverDictionary = {
  mounted() {
    this.cards = new Map();
    this.popover = null;
    this.activeToken = null;
    this.activeKey = null;
    this.pendingToken = null;
    this.showTimer = null;
    this.hideTimer = null;

    // `any-hover`/`any-pointer` keep hover working on hybrid desktop laptops
    // that also have a touchscreen.
    this.desktopQuery =
      window.matchMedia && window.matchMedia("(any-hover: hover) and (any-pointer: fine)");
    this.desktopHover = !this.desktopQuery || this.desktopQuery.matches;

    this.onMouseOver = (event) => this.handleMouseOver(event);
    this.onMouseOut = (event) => this.handleMouseOut(event);
    this.onFocusIn = (event) => this.handleFocusIn(event);
    this.onFocusOut = (event) => this.handleFocusOut(event);
    this.onClick = (event) => this.handleClick(event);
    this.onKeyDown = (event) => {
      if (event.key === "Escape") this.hide();
    };
    this.onScroll = (event) => this.handleScroll(event);
    this.onResize = () => this.hide();
    this.onPointerModeChange = (event) => {
      this.desktopHover = event.matches;
      if (!this.desktopHover) this.hide();
    };

    this.indexCards();

    this.el.addEventListener("mouseover", this.onMouseOver);
    this.el.addEventListener("mouseout", this.onMouseOut);
    this.el.addEventListener("focusin", this.onFocusIn);
    this.el.addEventListener("focusout", this.onFocusOut);
    this.el.addEventListener("click", this.onClick);
    document.addEventListener("keydown", this.onKeyDown);
    window.addEventListener("scroll", this.onScroll, true);
    window.addEventListener("resize", this.onResize);

    if (this.desktopQuery) {
      if (this.desktopQuery.addEventListener) {
        this.desktopQuery.addEventListener("change", this.onPointerModeChange);
      } else if (this.desktopQuery.addListener) {
        this.desktopQuery.addListener(this.onPointerModeChange);
      }
    }
  },

  updated() {
    this.indexCards();

    if (!this.activeToken || !this.activeToken.isConnected) {
      // Do not cancel a pending hover show just because a patch landed while
      // the user is hovering; only clean up an actually open/stale popover.
      if (this.activeToken || (this.popover && !this.popover.hidden)) {
        this.hide();
      }
      return;
    }

    const card = this.cards.get(this.activeToken.dataset.cardKey);
    if (!card) {
      this.hide();
      return;
    }

    if (this.popover && !this.popover.hidden) {
      const scrollTop = this.popover.scrollTop;
      this.popover.replaceChildren(this.cloneCard(card));
      this.positionPopover(this.activeToken);
      this.popover.scrollTop = scrollTop;
      // LiveView patches replace the token button's server attributes, so
      // restore the accessibility association while the card remains open.
      this.activeToken.setAttribute("aria-describedby", this.popover.id);
    }
  },

  destroyed() {
    this.clearTimers();
    this.el.removeEventListener("mouseover", this.onMouseOver);
    this.el.removeEventListener("mouseout", this.onMouseOut);
    this.el.removeEventListener("focusin", this.onFocusIn);
    this.el.removeEventListener("focusout", this.onFocusOut);
    this.el.removeEventListener("click", this.onClick);
    document.removeEventListener("keydown", this.onKeyDown);
    window.removeEventListener("scroll", this.onScroll, true);
    window.removeEventListener("resize", this.onResize);

    if (this.desktopQuery) {
      if (this.desktopQuery.removeEventListener) {
        this.desktopQuery.removeEventListener("change", this.onPointerModeChange);
      } else if (this.desktopQuery.removeListener) {
        this.desktopQuery.removeListener(this.onPointerModeChange);
      }
    }

    if (this.popover) {
      this.popover.remove();
      this.popover = null;
    }
  },

  indexCards() {
    this.cards = new Map();
    const nodes = this.el.querySelectorAll("[data-dictionary-card]");
    nodes.forEach((card) => {
      const key = card.dataset.dictionaryCard;
      if (key) this.cards.set(key, card);
    });
  },

  cloneCard(card) {
    const clone = card.cloneNode(true);
    clone.removeAttribute("data-dictionary-card");
    return clone;
  },

  tokenFromEvent(event) {
    if (!event.target || typeof event.target.closest !== "function") return null;
    const token = event.target.closest("[data-card-key]");
    if (!token || !this.el.contains(token)) return null;
    return token;
  },

  handleMouseOver(event) {
    if (!this.desktopHover) return;
    const token = this.tokenFromEvent(event);
    if (!token) return;

    if (event.relatedTarget && token.contains(event.relatedTarget)) return;

    window.clearTimeout(this.hideTimer);
    this.hideTimer = null;

    if (this.activeToken === token && this.popover && !this.popover.hidden) return;
    if (this.showTimer && this.pendingToken === token) return;

    window.clearTimeout(this.showTimer);
    this.pendingToken = token;
    this.showTimer = window.setTimeout(() => {
      this.showTimer = null;
      this.pendingToken = null;
      this.showForToken(token);
    }, SHOW_DELAY_MS);
  },

  handleMouseOut(event) {
    if (!this.desktopHover) return;
    const token = this.tokenFromEvent(event);
    if (!token) return;

    if (event.relatedTarget && token.contains(event.relatedTarget)) return;
    if (
      event.relatedTarget &&
      this.popover &&
      this.popover.contains(event.relatedTarget)
    ) {
      return;
    }

    window.clearTimeout(this.showTimer);
    this.showTimer = null;
    this.pendingToken = null;

    if (this.activeToken === token) {
      this.scheduleHide(HIDE_DELAY_MS);
    }
  },

  handleFocusIn(event) {
    if (!this.desktopHover && !this.isKeyboardFocus(event)) return;
    const token = this.tokenFromEvent(event);
    if (!token) return;
    window.clearTimeout(this.hideTimer);
    this.hideTimer = null;
    this.clearShowTimer();
    this.showForToken(token);
  },

  isKeyboardFocus(event) {
    const target = event.target;
    return Boolean(
      target && typeof target.matches === "function" && target.matches(":focus-visible")
    );
  },

  handleFocusOut(event) {
    const token = this.tokenFromEvent(event);
    if (!token) return;
    if (!this.desktopHover && this.activeToken !== token) return;

    if (
      event.relatedTarget &&
      ((this.popover && this.popover.contains(event.relatedTarget)) ||
        token.contains(event.relatedTarget))
    ) {
      return;
    }

    if (this.activeToken === token) this.scheduleHide(HIDE_DELAY_MS);
  },

  handleClick(event) {
    const token = this.tokenFromEvent(event);
    if (token) this.hide();
  },

  handleScroll(event) {
    const target = event.target;
    if (this.popover && target && typeof target.nodeType === "number" && this.popover.contains(target)) {
      return;
    }
    this.clearShowTimer();
    if (this.popover && !this.popover.hidden) this.hide();
  },

  shouldKeepForFocus() {
    if (!this.activeToken) return false;
    const active = document.activeElement;
    if (!active) return false;
    if (this.popover && this.popover.contains(active)) return true;

    return (
      active === this.activeToken &&
      typeof active.matches === "function" &&
      active.matches(":focus-visible")
    );
  },

  scheduleHide(delay) {
    if (this.shouldKeepForFocus()) return;

    window.clearTimeout(this.hideTimer);
    this.hideTimer = window.setTimeout(() => {
      this.hideTimer = null;
      if (this.shouldKeepForFocus()) return;
      this.hide();
    }, delay);
  },

  clearShowTimer() {
    window.clearTimeout(this.showTimer);
    this.showTimer = null;
    this.pendingToken = null;
  },

  clearTimers() {
    this.clearShowTimer();
    window.clearTimeout(this.hideTimer);
    this.hideTimer = null;
  },

  ensurePopover() {
    if (this.popover) return this.popover;

    const popover = document.createElement("div");
    popover.id = "hover-dictionary-popover";
    popover.setAttribute("role", "tooltip");
    popover.setAttribute("data-hover-dictionary", "true");
    popover.setAttribute("tabindex", "0");
    popover.hidden = true;
    popover.className = [
      "fixed z-[60] w-[min(23rem,calc(100vw-1rem))] max-h-[min(75vh,34rem)]",
      "overflow-y-auto overscroll-contain rounded-2xl border border-base-300/80",
      "bg-base-100/95 p-4 text-base-content shadow-2xl ring-1 ring-black/5",
      "backdrop-blur-md"
    ].join(" ");

    popover.addEventListener("mouseenter", () => {
      window.clearTimeout(this.hideTimer);
      this.hideTimer = null;
      this.clearShowTimer();
    });
    popover.addEventListener("mouseleave", () => {
      this.scheduleHide(100);
    });
    popover.addEventListener("focusout", (event) => {
      if (event.relatedTarget && popover.contains(event.relatedTarget)) return;
      this.scheduleHide(100);
    });

    document.body.appendChild(popover);
    this.popover = popover;
    return popover;
  },

  showForToken(token) {
    if (!token || !token.isConnected) return;
    const key = token.dataset.cardKey;
    if (!key) return;

    const card = this.cards.get(key);
    if (!card) return;

    const popover = this.ensurePopover();

    if (this.activeToken && this.activeToken !== token) {
      this.activeToken.removeAttribute("aria-describedby");
    }

    this.activeToken = token;
    this.activeKey = key;

    popover.replaceChildren(this.cloneCard(card));
    popover.dataset.cardKey = key;
    popover.hidden = false;
    popover.style.visibility = "hidden";

    this.positionPopover(token);

    popover.style.visibility = "visible";
    token.setAttribute("aria-describedby", popover.id);
  },

  positionPopover(token) {
    if (!this.popover || !token) return;

    const gap = 8;
    const margin = 8;
    const rect = token.getBoundingClientRect();
    const vw = window.innerWidth;
    const vh = window.innerHeight;

    // Measure natural height against the CSS cap, then pick whichever side of
    // the token has room. Constrain the card's max height to that side so the
    // pointer-active popover can never cover the word it describes.
    this.popover.style.maxHeight = "";
    const cardRect = this.popover.getBoundingClientRect();
    const width = cardRect.width;
    const naturalHeight = cardRect.height;

    const belowTop = rect.bottom + gap;
    const aboveTopLimit = rect.top - gap;
    const availableBelow = Math.max(0, vh - margin - belowTop);
    const availableAbove = Math.max(0, aboveTopLimit - margin);

    const placeBelow = naturalHeight <= availableBelow || availableBelow >= availableAbove;
    const available = placeBelow ? availableBelow : availableAbove;
    const height = Math.min(naturalHeight, available);

    this.popover.style.maxHeight = `${Math.max(0, Math.floor(height))}px`;

    let left = rect.left + rect.width / 2 - width / 2;
    left = Math.max(margin, Math.min(left, vw - margin - width));

    const top = placeBelow ? belowTop : Math.max(margin, aboveTopLimit - height);

    this.popover.style.left = `${Math.round(left)}px`;
    this.popover.style.top = `${Math.round(top)}px`;
  },

  hide() {
    this.clearTimers();

    if (this.activeToken) {
      this.activeToken.removeAttribute("aria-describedby");
    }

    if (this.popover) {
      this.popover.hidden = true;
      this.popover.replaceChildren();
      delete this.popover.dataset.cardKey;
    }

    this.activeToken = null;
    this.activeKey = null;
  }
};
