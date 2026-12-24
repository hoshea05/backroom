'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const { renderMarkdown } = require('../renderer/markdown');

test('markdown: paragraphs, headings, emphasis, inline code', () => {
  const html = renderMarkdown('# Title\n\nHello **bold** and *em* and `a<b>`.\n\n## Sub');
  assert.ok(html.includes('<h1>Title</h1>'));
  assert.ok(html.includes('<h2>Sub</h2>'));
  assert.ok(html.includes('<strong>bold</strong>'));
  assert.ok(html.includes('<em>em</em>'));
  assert.ok(html.includes('<code>a&lt;b&gt;</code>'));
});

test('markdown: escapes raw HTML', () => {
  const html = renderMarkdown('<script>alert(1)</script> & <img src=x onerror=1>');
  assert.ok(!html.includes('<script>'));
  assert.ok(!html.includes('<img'));
  assert.ok(html.includes('&lt;script&gt;'));
});

test('markdown: fenced code blocks keep text', () => {
  const html = renderMarkdown('Before\n\n```js\nconst x = "<b>";\nif (a < b) {}\n```\n\nAfter');
  assert.ok(html.includes('<span>js</span>'));
  const text = html.replace(/<[^>]+>/g, '');
  assert.ok(text.includes('const x = &quot;&lt;b&gt;&quot;;'));
  assert.ok(text.includes('if (a &lt; b) {}'));
  assert.ok(html.includes('<p>Before</p>'));
  assert.ok(html.includes('<p>After</p>'));
});

test('markdown: tables (FAQ style)', () => {
  const src = '| Effort | What happens |\n|---|---|\n| Quick | `flash` just does it |\n| Thorough | 1 × `pro` verdict |';
  const html = renderMarkdown(src);
  assert.ok(html.includes('<table class="md-table">'));
  assert.ok(html.includes('<th>Effort</th>'));
  assert.ok(html.includes('<td>Quick</td>'));
  assert.ok(html.includes('<code>pro</code>'));
  assert.equal((html.match(/<tr>/g) || []).length, 3);
});

test('markdown: lists, task items, blockquotes, hr', () => {
  const html = renderMarkdown('- one\n- [x] done\n- [ ] todo\n\n1. first\n2. second\n\n> quoted\n\n---');
  assert.ok(html.includes('<ul><li>one</li>'));
  assert.ok(html.includes('☑ done'));
  assert.ok(html.includes('☐ todo'));
  assert.ok(html.includes('<ol><li>first</li><li>second</li></ol>'));
  assert.ok(html.includes('<blockquote><p>quoted</p></blockquote>'));
  assert.ok(html.includes('<hr>'));
});

test('markdown: links are marked for external open, images are never fetched', () => {
  const html = renderMarkdown('[docs](https://example.com/a) ![shot](https://example.com/x.png) [bad](javascript:alert(1))');
  assert.ok(html.includes('class="md-link" data-href="https://example.com/a"'));
  assert.ok(html.includes('[image: shot]'));
  assert.ok(!html.includes('<img'));
  const injected = renderMarkdown('![](https://e/a/%3Cimg%20src=x%20onerror=alert(1)%3E)');
  assert.ok(!injected.includes('<img'));
  assert.ok(injected.includes('&lt;img'));
  assert.ok(!html.includes('javascript:'));
});

test('markdown: FAQ renders a table', () => {
  const faq = '| Effort | What happens |\n|---|---|\n| Quick | `main` does it |\n';
  const html = renderMarkdown(faq);
  assert.ok(html.includes('<table'));
  assert.ok(html.includes('<td>Quick</td>'));
});

test('code colours: nothing is lost, and strings and comments win over what is in them', () => {
  const { pieces, highlight } = require('../renderer/highlight');
  const kinds = (code, lang) => pieces(code, lang).map(([a, b, k]) => [k, code.slice(a, b)]);
  assert.deepStrictEqual(kinds('let a = "if // x"; // if', 'js'), [
    ['keyword', 'let'],
    ['string', '"if // x"'],
    ['comment', '// if'],
  ]);
  assert.deepStrictEqual(kinds('echo a#b $HOME # c', 'sh'), [
    ['keyword', 'echo'],
    ['property', '$HOME'],
    ['comment', '# c'],
  ]);
  assert.deepStrictEqual(kinds('+a\n b\n-c', 'diff'), [['added', '+a'], ['removed', '-c']]);
  assert.deepStrictEqual(kinds('<a href="x">if</a>', 'html').map((x) => x[0]), ['keyword', 'property', 'string', 'keyword']);
  assert.deepStrictEqual(pieces('if x', 'unknown'), []);
  const odd = "x = '''a\n\\";
  assert.strictEqual(highlight(odd, 'py').replace(/<[^>]+>/g, ''), odd);
});

test('markdown: links and pictures of the manual only work inside the manual', () => {
  const src = '[a](tasks.md) ![x](images/x.jpg) ![y](../../y.png)';
  assert.ok(!renderMarkdown(src).includes('<img') && !renderMarkdown(src).includes('<a'));
  const html = renderMarkdown(src, '../manual');
  assert.ok(html.includes('src="../manual/images/x.jpg"') && html.includes('data-href="tasks.md"'));
  assert.ok(!html.includes('y.png"'));
});
