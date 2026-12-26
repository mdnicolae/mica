const out = document.getElementById('out');
let mermaidReady, n = 0;

function loadMermaid() {
  return mermaidReady ??= new Promise((ok, no) => {
    const s = document.createElement('script');
    s.src = 'mermaid.min.js';
    s.onload = ok;
    s.onerror = () => no(new Error('mermaid did not load'));
    document.head.append(s);
  });
}

async function micaRender(kind, src, o) {
  out.className = kind === 'block' || kind === 'inline' ? 'math' : kind;
  out.replaceChildren();
  out.style.width = kind === 'html' ? o.width + 'px' : '';
  out.style.fontSize = o.size + 'px';
  document.body.style.color = o.color;
  document.documentElement.style.setProperty('--accent', o.accent);
  let depth = 0;
  if (out.className === 'math') {
    katex.render(src, out, { displayMode: kind === 'block', throwOnError: true, trust: false });
    if (kind === 'inline') out.insertAdjacentHTML('beforeend', '<i id="base" style="display:inline-block"></i>');
  } else if (kind === 'mermaid') {
    await loadMermaid();
    mermaid.initialize({
      startOnLoad: false, securityLevel: 'strict', theme: 'base', fontFamily: '-apple-system',
      themeVariables: {
        darkMode: o.dark, background: 'transparent', primaryColor: o.fill, primaryTextColor: o.color, primaryBorderColor: o.accent,
        lineColor: o.color, textColor: o.color, secondaryColor: o.fill, tertiaryColor: o.fill, edgeLabelBackground: o.fill, fontSize: '14px',
      },
    });
    const { svg } = await mermaid.render('m' + ++n, src);
    out.innerHTML = svg;
    const el = out.querySelector('svg'), box = el.viewBox.baseVal;
    el.style.maxWidth = 'none';
    el.style.width = Math.min(o.width - 4, box.width) + 'px';
    el.style.height = 'auto';
    el.style.display = 'block';
  } else {
    const t = new DOMParser().parseFromString(`<base href="${o.base}">` + src, 'text/html');
    t.querySelectorAll('script, iframe, object, embed, link, meta').forEach(e => e.remove());
    t.querySelectorAll('img[src]').forEach(e => { try { e.setAttribute('src', new URL(e.getAttribute('src'), o.base).href) } catch {} });
    t.querySelectorAll('base').forEach(e => e.remove());
    out.replaceChildren(...document.adoptNode(t.body).childNodes);
    await Promise.all([...out.querySelectorAll('img')].map(i => i.complete ? 0 : new Promise(r => { i.onload = i.onerror = r; setTimeout(r, 8000) })));
  }
  // Fonts start loading only once something laid out needs them.
  out.getBoundingClientRect();
  await document.fonts.ready;
  await new Promise(r => setTimeout(r, 0));
  await document.fonts.ready;
  const r = out.getBoundingClientRect();
  // An empty inline block sits exactly on the baseline.
  const base = document.getElementById('base');
  if (base) depth = Math.ceil(r.height) - (base.getBoundingClientRect().bottom - r.top);
  return { w: Math.ceil(r.width), h: Math.ceil(r.height), depth };
}
