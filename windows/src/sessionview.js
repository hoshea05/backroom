'use strict';
// Sends conversation snapshots to the window. Streaming changes a session dozens of times a
// second; sending the whole history (with pasted screenshots) each time copied megabytes per
// update. This coalesces updates and, after a first full snapshot, sends only the changed tail:
//   { key, state (no items), itemsFrom, items }  replaces the items from `itemsFrom` onward.
// Items are replaced, never edited in place, so comparing references finds what changed.

class SessionView {
  constructor({ send, minMs = 40 }) {
    this.send = send;
    this.minMs = minMs;
    this.latest = null;
    this.timer = null;
    this.sentAt = 0;
    this.sentKey = null;
    this.sentItems = null;
  }

  push(snapshot) {
    const switched = !this.latest || this.latest.key !== snapshot.key;
    this.latest = snapshot;
    const wait = this.sentAt + this.minMs - Date.now();
    // Another conversation shows at once; updates of the same one are paced.
    if (switched || wait <= 0) this.flush();
    else if (!this.timer) this.timer = setTimeout(() => this.flush(), wait);
  }

  flush() {
    if (this.timer) clearTimeout(this.timer);
    this.timer = null;
    const snap = this.latest;
    if (!snap) return;
    this.sentAt = Date.now();
    const items = snap.state && Array.isArray(snap.state.items) ? snap.state.items : null;
    const prev = this.sentKey === snap.key ? this.sentItems : null;
    this.sentKey = snap.key;
    this.sentItems = items ? items.slice() : null;
    if (!items || !prev) {
      this.send(snap);
      return;
    }
    const n = Math.min(prev.length, items.length);
    let from = 0;
    while (from < n && prev[from] === items[from]) from += 1;
    const { items: _all, ...state } = snap.state;
    this.send({ key: snap.key, state, itemsFrom: from, items: items.slice(from) });
  }

  // The window has no usable copy (first load, reload, missed update): start over in full.
  resend() {
    this.sentKey = null;
    this.sentItems = null;
    this.flush();
  }

  stop() {
    if (this.timer) clearTimeout(this.timer);
    this.timer = null;
  }
}

module.exports = { SessionView };
