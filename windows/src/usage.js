'use strict';
// Amounts and tokens the way every window writes them.

const money = (v) => (v > 0 && v < 0.01 ? '<¥0.01' : '¥' + v.toFixed(2));
const countText = (n) => (n >= 1e6 ? (n / 1e6).toFixed(1) + 'M' : n >= 1000 ? (n / 1000).toFixed(1) + 'K' : String(Math.floor(n)));

module.exports = { money, countText };
