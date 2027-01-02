'use strict';
// Counts the time a conversation is at work: not while it waits for the owner's answer, and not
// between a stopped turn and the next one. Mirrors WorkClock.swift. Times are in milliseconds.

class WorkClock {
  constructor() {
    this.total = 0;
    this.since = null;
    this.asking = false;
  }

  start(now = Date.now()) {
    if (this.since === null && !this.asking) this.since = now;
  }

  stop(now = Date.now()) {
    if (this.since !== null) this.total += Math.max(now - this.since, 0);
    this.since = null;
    this.asking = false;
  }

  // The owner has to answer first. Only a conversation at work goes on afterwards.
  ask(now = Date.now()) {
    if (this.since === null) return;
    this.stop(now);
    this.asking = true;
  }

  answer(now = Date.now()) {
    if (!this.asking) return;
    this.asking = false;
    this.since = now;
  }

  // The time so far, and begins again. `goesOn`: something is still at work.
  take(goesOn, now = Date.now()) {
    this.stop(now);
    const { total } = this;
    this.total = 0;
    if (goesOn) this.since = now;
    return total;
  }
}

module.exports = { WorkClock };
