'use strict';
// The manual's own window: the pages on the left, one of them on the right. Mirrors ManualView.swift.

(async () => {
  const api = window.backroom;
  const { renderMarkdown } = window.BackroomMarkdown;
  const side = document.getElementById('manual-pages');
  const page = document.getElementById('manual-page');
  const query = document.getElementById('manual-query');
  const ON_GITHUB = 'https://github.com/hoshea05/backroom/blob/mac/dev/docs/manual/README.md';
  const { zoom, pages } = await api.action('manual');
  let current = 'README.md';

  document.documentElement.style.setProperty('--z', String(zoom));

  function list() {
    const q = query.value.trim().toLowerCase();
    side.replaceChildren(
      ...pages
        .filter((p) => !q || p.title.toLowerCase().includes(q) || p.text.toLowerCase().includes(q))
        .map((p) => {
          const b = document.createElement('button');
          b.type = 'button';
          b.className = 'side-row' + (p.file === current ? ' selected' : '');
          b.textContent = p.title;
          b.addEventListener('click', () => show(p.file));
          return b;
        })
    );
  }

  function show(file) {
    const p = pages.find((x) => x.file === file);
    if (!p) return;
    current = file;
    page.innerHTML = `<div class="md manual-text">${renderMarkdown(p.text, '../manual')}</div>`;
    page.scrollTop = 0;
    list();
  }

  document.addEventListener('click', (e) => {
    const link = e.target.closest('.md-link');
    if (link) {
      e.preventDefault();
      if (link.dataset.href.endsWith('.md') && !link.dataset.href.includes(':')) show(link.dataset.href);
      else api.action('openExternal', link.dataset.href);
    }
    const copy = e.target.closest('.code-copy');
    if (copy) api.copyText(copy.closest('.code-card').querySelector('code').textContent);
  });
  query.addEventListener('input', list);

  if (pages.length) show(current);
  else {
    query.remove();
    page.innerHTML = `<div class="page-message"><div class="page-message-title">The manual is missing in this copy of Backroom</div><a href="#" class="md-link" data-href="${ON_GITHUB}">Open it on GitHub</a></div>`;
  }
})();
