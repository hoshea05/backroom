'use strict';
// Colours for code blocks: a small scanner that knows comments, strings, numbers and keywords of
// the usual languages. An unknown language stays plain. Mirrors CodeHighlighter.swift.

(() => {
  const ALIAS = {
    javascript: 'js jsx mjs cjs node',
    typescript: 'ts tsx',
    python: 'py python3',
    bash: 'sh zsh shell console shellsession fish',
    yaml: 'yml',
    rust: 'rs',
    go: 'golang',
    kotlin: 'kt',
    csharp: 'cs c#',
    cpp: 'c++ cc hpp cxx',
    c: 'h objc objective-c m',
    html: 'htm xml svg vue plist xhtml',
    json: 'jsonc json5 jsonl',
    css: 'scss less',
    diff: 'patch',
    powershell: 'ps1 pwsh',
    ruby: 'rb',
    '': 'text txt plaintext plain none',
  };
  const NAMES = new Map(Object.entries(ALIAS).flatMap(([name, others]) => others.split(' ').map((o) => [o, name])));

  function languageName(language) {
    const l = String(language || '').toLowerCase();
    return NAMES.has(l) ? NAMES.get(l) : l;
  }

  const set = (words) => new Set(words.trim().split(/\s+/));

  // line, block: comments. quotes: strings on one line; long: strings that may run over several.
  // keys: `name:` and `"name":` are properties. types: capitalised words are types.
  const RULES = {
    swift: {
      line: ['//'], block: ['/*', '*/'], triple: true, quotes: '"',
      words: set(`
        actor any as associatedtype async await break case catch class continue convenience default defer deinit didSet do else enum extension
        fallthrough false fileprivate final for func get guard if import in indirect infix init inout internal is isolated lazy let mutating nil
        nonisolated open operator optional override private protocol public repeat required rethrows return self Self set some static struct
        subscript super switch throw throws true try typealias unowned var weak where while willSet`),
    },
    javascript: {
      line: ['//'], block: ['/*', '*/'],
      words: set(`
        break case catch class const continue debugger default delete do else export extends false finally for from function if import in instanceof
        let new null of return static super switch this throw true try typeof undefined var void while yield async await get set`),
    },
    typescript: {
      line: ['//'], block: ['/*', '*/'],
      words: set(`
        break case catch class const continue debugger default delete do else export extends false finally for from function if import in instanceof
        let new null of return static super switch this throw true try typeof undefined var void while yield async await get set abstract any as
        boolean declare enum implements interface is keyof namespace never number private protected public readonly string type unknown satisfies`),
    },
    java: {
      line: ['//'], block: ['/*', '*/'],
      words: set(`
        abstract boolean break byte case catch char class const continue default do double else enum extends false final finally float for if
        implements import instanceof int interface long native new null package private protected public record return short static super switch
        synchronized this throw throws transient true try var void volatile while`),
    },
    kotlin: {
      line: ['//'], block: ['/*', '*/'], triple: true,
      words: set(`
        as break by class companion constructor continue data do else enum false for fun if import in init interface internal is lateinit null
        object open override package private protected public return sealed super suspend this throw true try typealias val var when while`),
    },
    csharp: {
      line: ['//'], block: ['/*', '*/'],
      words: set(`
        abstract as async await base bool break byte case catch char class const continue decimal default delegate do double else enum event false
        finally float for foreach get if in int interface internal is lock long namespace new null object out override params private protected
        public readonly record ref return sealed set short static string struct switch this throw true try typeof uint ulong using var virtual void
        while yield`),
    },
    go: {
      line: ['//'], block: ['/*', '*/'],
      words: set(`
        break case chan const continue default defer else fallthrough false for func go goto if import interface iota map nil package range return
        select struct switch true type var bool byte error float32 float64 int int32 int64 rune string uint`),
    },
    rust: {
      line: ['//'], block: ['/*', '*/'], quotes: '"',
      words: set(`
        as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod move mut pub ref return self Self
        static struct super trait true type unsafe use where while bool char f32 f64 i32 i64 str u8 u32 u64 usize`),
    },
    c: {
      line: ['//'], block: ['/*', '*/'],
      words: set(`
        auto break case char const continue default do double else enum extern float for goto if inline int long register return short signed sizeof
        static struct switch typedef union unsigned void volatile while bool true false NULL nil self id`),
    },
    cpp: {
      line: ['//'], block: ['/*', '*/'],
      words: set(`
        auto break case char const continue default do double else enum extern float for goto if inline int long register return short signed sizeof
        static struct switch typedef union unsigned void volatile while bool true false NULL nil self id catch class constexpr const_cast delete
        explicit export final friend mutable namespace new noexcept nullptr operator override private protected public template this throw try
        typename using virtual`),
    },
    php: {
      line: ['//', '#'], block: ['/*', '*/'], variables: true,
      words: set(`
        abstract array as break case catch class const continue default do echo else elseif extends false final finally fn for foreach function
        global if implements interface isset namespace new null private protected public require require_once return static switch this throw true
        try use var while`),
    },
    python: {
      line: ['#'], triple: true,
      words: set(`
        False None True and as assert async await break case class continue def del elif else except finally for from global if import in is lambda
        match nonlocal not or pass raise return self try while with yield`),
    },
    ruby: {
      line: ['#'],
      words: set(`
        alias and begin break case class def do else elsif end ensure false for if in module next nil not or redo require rescue retry return self
        super then true undef unless until when while yield`),
    },
    bash: {
      line: ['#'], long: '"\'`', types: false, variables: true,
      words: set(`
        case do done elif else esac exit export fi for function if in local return set shift source then trap unset until while cd echo sudo eval
        exec read alias`),
    },
    powershell: {
      line: ['#'], block: ['<#', '#>'], variables: true, anyCase: true, types: false,
      words: set(`
        begin break catch continue do else elseif end exit filter finally for foreach function if in param process return switch throw trap try
        until while`),
    },
    sql: {
      line: ['--'], block: ['/*', '*/'], anyCase: true, types: false,
      words: set(`
        add all alter and as asc begin between by case check column commit constraint create default delete desc distinct drop else end exists
        foreign from full group having if in index inner insert into is join key left like limit not null offset on or order outer primary
        references right rollback select set table then transaction union unique update values view when where with integer text varchar`),
    },
    json: { line: ['//'], block: ['/*', '*/'], keys: true, types: false, quotes: '"', words: set('true false null') },
    yaml: { line: ['#'], keys: true, types: false, words: set('true false null yes no on off') },
    toml: { line: ['#'], types: false, triple: true, words: set('true false') },
    css: { line: ['//'], block: ['/*', '*/'], keys: true, types: false, words: set('important media import keyframes supports from to') },
    dockerfile: {
      line: ['#'], types: false, variables: true,
      words: set(`
        FROM RUN CMD LABEL EXPOSE ENV ADD COPY ENTRYPOINT VOLUME USER WORKDIR ARG ONBUILD HEALTHCHECK SHELL AS`),
    },
  };

  const MAX = 200000;
  const isDigit = (c) => c >= 48 && c <= 57;
  const isLetter = (c) => (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c === 95 || c > 127;
  const isWord = (c) => isLetter(c) || isDigit(c);

  function diffPieces(s) {
    const out = [];
    let start = 0;
    for (const line of s.split('\n')) {
      const kind = { '+': 'added', '-': 'removed', '@': 'function' }[line[0]];
      if (kind) out.push([start, start + line.length, kind]);
      start += line.length + 1;
    }
    return out;
  }

  function markupPieces(s) {
    const out = [];
    const code = (i) => s.charCodeAt(i);
    const inName = (i) => i < s.length && (isWord(code(i)) || s[i] === '-' || s[i] === ':');
    let i = 0;
    while (i < s.length) {
      if (s[i] !== '<') {
        i += 1;
        continue;
      }
      if (s.startsWith('<!--', i)) {
        const end = s.indexOf('-->', i + 4);
        const k = end < 0 ? s.length : end + 3;
        out.push([i, k, 'comment']);
        i = k;
        continue;
      }
      let k = i + 1;
      while ('/!?'.includes(s[k]) && k < s.length) k += 1;
      const tag = k;
      while (inName(k)) k += 1;
      if (k === tag) {
        i += 1;
        continue;
      }
      out.push([tag, k, 'keyword']);
      while (k < s.length && s[k] !== '>') {
        const from = k;
        if (s[k] === '"' || s[k] === "'") {
          const end = s.indexOf(s[k], k + 1);
          k = end < 0 ? s.length : end + 1;
          out.push([from, k, 'string']);
        } else if (isLetter(code(k))) {
          while (inName(k)) k += 1;
          out.push([from, k, 'property']);
        } else k += 1;
      }
      i = k;
    }
    return out;
  }

  // Coloured pieces [from, to, kind], in order and without overlaps.
  function pieces(s, language) {
    if (s.length >= MAX) return [];
    const lang = languageName(language);
    if (lang === 'diff') return diffPieces(s);
    if (lang === 'html') return markupPieces(s);
    if (!Object.hasOwn(RULES, lang)) return [];
    const r = { quotes: '"\'', long: '`', types: true, ...RULES[lang] };
    const out = [];
    const code = (i) => s.charCodeAt(i);
    // What follows, past spaces.
    const next = (i) => {
      let k = i;
      while (s[k] === ' ') k += 1;
      return s[k];
    };
    const word = (from) => {
      let k = from;
      while (k < s.length && isWord(code(k))) k += 1;
      return k;
    };
    let i = 0;
    while (i < s.length) {
      const ch = s[i];
      const c = code(i);
      let k = i;
      let kind = null;
      if (r.block && s.startsWith(r.block[0], i)) {
        const end = s.indexOf(r.block[1], i + r.block[0].length);
        k = end < 0 ? s.length : end + r.block[1].length;
        kind = 'comment';
      } else if (r.line.some((m) => s.startsWith(m, i)) && (ch !== '#' || i === 0 || code(i - 1) <= 32)) {
        // In shell and YAML a # inside a word is no comment.
        const end = s.indexOf('\n', i);
        k = end < 0 ? s.length : end;
        kind = 'comment';
      } else if (r.quotes.includes(ch) || r.long.includes(ch)) {
        const three = r.triple && s.startsWith(ch.repeat(3), i);
        const close = three ? ch.repeat(3) : ch;
        k = i + close.length;
        while (k < s.length) {
          if (s[k] === '\\') k += 2;
          else if (s.startsWith(close, k)) {
            k += close.length;
            break;
          } else if (!three && s[k] === '\n' && !r.long.includes(ch)) break;
          else k += 1;
        }
        k = Math.min(k, s.length);
        kind = r.keys && next(k) === ':' ? 'property' : 'string';
      } else if (r.variables && ch === '$' && i + 1 < s.length) {
        if (s[i + 1] === '{') {
          k = i + 1;
          while (k < s.length && s[k] !== '}' && s[k] !== '\n') k += 1;
          k = Math.min(k + 1, s.length);
        } else k = Math.max(word(i + 1), i + 1);
        kind = 'property';
      } else if (ch === '@' && r.types && i + 1 < s.length && isLetter(code(i + 1))) {
        k = word(i + 1);
        kind = 'keyword';
      } else if (isDigit(c)) {
        while (k < s.length && (isWord(code(k)) || (s[k] === '.' && isDigit(code(k + 1))))) k += 1;
        kind = 'number';
      } else if (isLetter(c)) {
        while (k < s.length && (isWord(code(k)) || (r.keys && s[k] === '-'))) k += 1;
        const w = s.slice(i, k);
        if (r.keys && next(k) === ':') kind = 'property';
        else if (s[i - 1] !== '.' && r.words.has(r.anyCase ? w.toLowerCase() : w)) kind = 'keyword';
        else if (s[k] === '(') kind = 'function';
        else if (r.types && /^[A-Z]/.test(w) && /[a-z]/.test(w)) kind = 'type';
      } else k = i + 1;
      if (kind) out.push([i, k, kind]);
      i = k;
    }
    return out;
  }

  const ESCAPE = { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' };
  const escapeHtml = (s) => s.replace(/[&<>"]/g, (ch) => ESCAPE[ch]);

  function highlight(source, language) {
    let out = '';
    let at = 0;
    for (const [from, to, kind] of pieces(source, language)) {
      out += `${escapeHtml(source.slice(at, from))}<span class="hl-${kind}">${escapeHtml(source.slice(from, to))}</span>`;
      at = to;
    }
    return out + escapeHtml(source.slice(at));
  }

  const api = { languageName, pieces, highlight };
  if (typeof window !== 'undefined') window.BackroomCode = api;
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
})();
