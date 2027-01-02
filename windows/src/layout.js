'use strict';
// How wide the chat and the panel beside it are, and where a dragged project tab lands. Pure, so it
// can be tested; the window uses it too. Mirrors PanelLayout.swift and moveSlot in ProjectTabs.swift.

(() => {
  const SIZES = { minChat: 380, minPanel: 340, handle: 8, sideChat: 300 };
  const clamp = (x, low, high) => Math.max(low, Math.min(x, high));

  // `content`: what the panel shows, 'thread', 'board', 'page' or 'list'. `wanted`: the width the owner
  // gave it, 0 when they never did. `side`: the side chat is open. Returns { chat, panel, side, drag }
  // in pixels: 0 is not shown, and `side` is part of the one that has it.
  function split({ width, content, folded = false, full = false, wanted = 0, side = false }) {
    if (folded) return { chat: width, panel: 0, drag: false };
    if (content === 'thread' && full) return { chat: 0, panel: width, drag: false };
    const room = width - SIZES.handle;
    if (content === 'board') {
      const chat = Math.round(clamp(width * 0.32, SIZES.minChat, 460));
      return { chat, panel: room - chat, drag: false };
    }
    if (content === 'page') {
      const panel = Math.round(Math.min(Math.max(width * 0.5, 420), 760, room - SIZES.minChat));
      return { chat: room - panel, panel, drag: false };
    }
    // The side chat takes its place beside the conversation it is about.
    const extra = side ? SIZES.sideChat + 1 : 0;
    const base = wanted > 0 ? wanted : clamp(width * 0.36, 360, 520);
    const panel = Math.round(clampPanel(base, width, extra) + (content === 'thread' ? extra : 0));
    const chat = room - panel;
    if (content === 'thread' && chat < SIZES.minChat) return { chat: 0, panel: width, drag: false };
    return { chat, panel, drag: true };
  }

  const clampPanel = (panel, width, extra = 0) => Math.max(SIZES.minPanel, Math.min(panel, width - SIZES.handle - SIZES.minChat - extra));

  // Where a dragged tab would go: how many of the other tabs have their middle before it. `tabs` are
  // the places of all tabs ({ left, width }), `from` the index of the dragged one, `middle` its middle.
  function dropSlot(tabs, from, middle) {
    return tabs.filter((t, i) => i !== from && t.left + t.width / 2 < middle).length;
  }

  const api = { SIZES, split, clampPanel, dropSlot };
  if (typeof window !== 'undefined') window.BackroomLayout = api;
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
})();
