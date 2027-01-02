// The page has no network or file permissions. Rasterize only data URLs.
async function rasterize(url, width, height) {
  const img = new Image();
  img.src = url;
  await img.decode();
  const canvas = document.createElement('canvas');
  // Bound raster memory independently of the layout in logical pixels.
  const scale = kind === 3
    ? Math.min(1, 2048 / img.naturalWidth, 2048 / img.naturalHeight)
    : Math.min(1, 800 / img.naturalWidth, 640 / img.naturalHeight);
  canvas.width = width || Math.ceil(img.naturalWidth * scale);
  canvas.height = height || Math.ceil(img.naturalHeight * scale);
  canvas.getContext('2d').drawImage(img, 0, 0, canvas.width, canvas.height);
  const png = canvas.toDataURL().split(',')[1];
  return kind === 3 ? [png, img.naturalWidth, img.naturalHeight] : png;
}

// Parse into inert template contents. Never insert the supplied nodes, event
// handlers, URLs or stylesheets into the page or its serialized SVG.
function htmlPreview() {
  const template = document.createElement('template');
  template.innerHTML = source;
  const tags = new Set((
    'a abbr article aside b blockquote br caption cite code dd del div dl dt em figcaption figure footer ' +
    'h1 h2 h3 h4 h5 h6 header hr i ins kbd li main mark nav ol p pre q s samp section small span strong ' +
    'sub sup table tbody td tfoot th thead tr u ul var wbr details summary input label output'
  ).split(' '));
  // Read the parsed longhands so e.g. a background may contribute a color
  // without ever contributing an image, import, or other resource reference.
  const properties = new Set((
    'color background-color font-family font-size font-weight font-style line-height letter-spacing ' +
    'text-align text-decoration-line text-transform white-space vertical-align display width height ' +
    'min-width max-width min-height max-height flex-direction flex-wrap flex-grow flex-shrink flex-basis ' +
    'justify-content align-items row-gap column-gap border-collapse border-spacing'
  ).split(' '));
  const edges = /^(?:margin|padding|border)-(?:top|right|bottom|left)(?:-(?:width|color|style|left-radius|right-radius))?$/;
  let count = 0;
  function append(parent, node, depth) {
    if (++count > 2048 || depth > 48) throw new Error('HTML too complex');
    if (node.nodeType === Node.TEXT_NODE) {
      parent.append(node.data);
      return;
    }
    if (!(node instanceof HTMLElement) || !tags.has(node.localName)) return;
    const el = document.createElement(node.localName);
    if (node.localName === 'pre') el.style.whiteSpace = 'pre-wrap';
    if (node.localName === 'a') el.style.textDecoration = 'underline';
    // Keep native controls and declarative slider bindings. A missing or
    // unsupported type must never turn into an editable field.
    if (node.localName === 'input') {
      if (!['range', 'radio', 'checkbox'].includes(node.type)) return;
      el.type = node.type;
      for (const attr of ['id', 'name', 'min', 'max', 'step', 'value', 'checked']) {
        if (node.hasAttribute(attr)) el.setAttribute(attr, node.getAttribute(attr));
      }
    }
    if (node.localName === 'details') el.open = node.open;
    if (node.localName === 'label' || node.localName === 'output') {
      if (node.hasAttribute('for')) el.setAttribute('for', node.getAttribute('for'));
      if (node.hasAttribute('data-factor')) el.dataset.factor = node.dataset.factor;
    }
    if (node.hasAttribute('data-bar')) el.dataset.bar = node.dataset.bar;
    for (let i = 0; i < node.style.length; i++) {
      const prop = node.style[i];
      if (properties.has(prop) || edges.test(prop)) el.style.setProperty(prop, node.style.getPropertyValue(prop));
    }
    for (const child of node.childNodes) append(el, child, depth + 1);
    parent.append(el);
  }
  const content = document.createElement('div');
  content.style.cssText = 'display:flow-root;box-sizing:border-box;padding:12px;font:16px/1.4 system-ui;overflow-wrap:anywhere';
  content.style.width = htmlWidth + 'px';
  content.style.backgroundColor = bg;
  content.style.color = dark ? '#e6edf3' : '#1f2328';
  for (const node of template.content.childNodes) append(content, node, 0);
  // Use the same CSS layout for measurement and for the isolated SVG image.
  const host = document.createElement('div');
  host.attachShadow({ mode: 'closed' }).append(content);
  document.body.append(host);
  let height;
  try {
    bindRanges(content);
    height = Math.ceil(content.getBoundingClientRect().height);
    if (height <= 24 || height > 2048 || content.scrollHeight > 2048)
      throw new Error('Empty or oversized HTML preview');
  } finally {
    host.remove();
  }
  const root = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
  root.setAttribute('viewBox', '0 0 ' + htmlWidth + ' ' + height);
  const box = document.createElementNS(root.namespaceURI, 'foreignObject');
  box.setAttribute('width', htmlWidth);
  box.setAttribute('height', height);
  box.append(content);
  root.append(box);
  // Only the rebuilt DOM may enter the on-screen page. Keep the raster as
  // a fallback while loading, scrolling or compositing overlapping windows.
  return { root, width: htmlWidth, height, markup: content.outerHTML };
}

// Resolve inherited styles and group transforms at the original SVG size,
// before the raster budget or the offscreen page can shrink the labels.
function measureLabels(root, width, height) {
  root.style.maxWidth = 'none';
  root.style.width = width + 'px';
  root.style.height = height + 'px';
  document.body.append(root);
  try {
    // Prefer node labels over smaller edge annotations and larger titles.
    for (const selector of ['text.pele-label', 'text']) {
      const sizes = [];
      for (const text of root.querySelectorAll(selector)) {
        if (!text.textContent.trim()) continue;
        const label = text.querySelector('tspan') || text;
        const style = getComputedStyle(label);
        const matrix = label.getCTM();
        if (!matrix || style.display === 'none' || style.visibility === 'hidden') continue;
        const size = parseFloat(style.fontSize) * Math.hypot(matrix.c, matrix.d);
        if (Number.isFinite(size) && size > 0) sizes.push(size);
      }
      if (sizes.length) {
        sizes.sort((a, b) => a - b);
        const mid = Math.floor(sizes.length / 2);
        return sizes.length % 2 ? sizes[mid] : (sizes[mid - 1] + sizes[mid]) / 2;
      }
    }
  } finally {
    root.remove();
  }
}

if (kind === 3) return rasterize(source);
if (kind === 4) return rasterize('data:image/svg+xml;charset=utf-8,' + encodeURIComponent(source));
let root, width, height, labelSize, markup;
if (kind === 5) {
  ({ root, width, height, markup } = htmlPreview());
} else if (kind === 1 || kind === 2) {
  await MathJax.startup.promise;
  MathJax.texReset();
  const wrapper = MathJax.tex2svg(source, { display: kind === 1 });
  if (wrapper.querySelector('[data-mml-node="merror"]')) throw new Error('Invalid formula');
  root = wrapper.querySelector('svg');
  root.setAttribute('xmlns', 'http://www.w3.org/2000/svg');
  root.style.color = dark ? '#e6edf3' : '#1f2328';
  const box = root.viewBox.baseVal;
  width = box.width * 0.021;
  height = box.height * 0.021;
} else {
  let svg;
  ({ svg, width, height } = pele.render(source, {
    links: false,
    images: false,
    padding: 12,
    maxWidth: 800,
  }));
  if (!(width > 0 && height > 0)) throw new Error('Empty diagram');

  const doc = new DOMParser().parseFromString(svg, 'image/svg+xml');
  root = doc.documentElement;
  if (root.localName !== 'svg') throw new Error('Invalid SVG');

  root.setAttribute('data-theme', dark ? 'dark' : 'light');
  root.style.setProperty('--editor-background', bg);
  for (const css of styles) {
    if (!css) continue;
    const style = doc.createElementNS(root.namespaceURI, 'style');
    style.textContent = css;
    root.appendChild(style);
  }
  if (optimizeSize) labelSize = measureLabels(root, width, height);
}
// Rasterize small labels for the default 16pt font within the inline pixel
// budget. Each window computes its own display scale from the SVG measurements.
const scale = kind === 5 ? Math.min(1, Math.sqrt(1024 * 1024 / (width * height))) : labelSize
  ? Math.min(Math.max(1, 16 / labelSize), 4096 / width, 4096 / height, Math.sqrt(800 * 640 / (width * height)))
  : Math.min(1, 800 / width, 640 / height);
let w = Math.max(1, Math.ceil(width * scale)) * density;
let h = Math.max(1, Math.ceil(height * scale)) * density;
if (zoom) {
  // Preserve the inline aspect ratio and limit the overlay to 32 MiB of RGBA.
  const factor = Math.min(4096 / w, 4096 / h, Math.sqrt(8 * 1024 * 1024 / (w * h)));
  w = Math.floor(w * factor);
  h = Math.floor(h * factor);
}
root.style.maxWidth = 'none';
root.style.width = w + 'px';
root.style.height = h + 'px';
const xml = new XMLSerializer().serializeToString(root);
const png = await rasterize('data:image/svg+xml;charset=utf-8,' + encodeURIComponent(xml), w, h);
if (kind === 5) return [png, width, height, markup];
return labelSize ? [png, width, height, labelSize] : png;
