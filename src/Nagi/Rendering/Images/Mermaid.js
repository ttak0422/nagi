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

if (kind === 3) return rasterize(source);
if (kind === 4) return rasterize('data:image/svg+xml;charset=utf-8,' + encodeURIComponent(source));
let root, width, height;
if (kind === 1 || kind === 2) {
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
}
const scale = Math.min(1, 800 / width, 640 / height);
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
return rasterize('data:image/svg+xml;charset=utf-8,' + encodeURIComponent(xml), w, h);
