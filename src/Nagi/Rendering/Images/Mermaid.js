// WKWebView passes the diagram and styles as arguments to this async function body.
const { svg, width, height } = pele.render(source, {
  links: false,
  images: false,
  padding: 12,
  maxWidth: 800,
});
if (!(width > 0 && height > 0)) throw new Error('Empty diagram');

const doc = new DOMParser().parseFromString(svg, 'image/svg+xml');
const root = doc.documentElement;
if (root.localName !== 'svg') throw new Error('Invalid SVG');

root.setAttribute('data-theme', dark ? 'dark' : 'light');
root.style.setProperty('--editor-background', bg);
for (const css of styles) {
  if (!css) continue;
  const style = doc.createElementNS(root.namespaceURI, 'style');
  style.textContent = css;
  root.appendChild(style);
}

// Rasterize the SVG alone so transparent pixels show the editor underneath.
const scale = Math.min(1, 800 / width, 640 / height);
const canvas = document.createElement('canvas');
canvas.width = Math.ceil(width * scale) * density;
canvas.height = Math.ceil(height * scale) * density;
root.style.maxWidth = 'none';
root.style.width = canvas.width + 'px';
root.style.height = canvas.height + 'px';

const img = new Image();
const xml = new XMLSerializer().serializeToString(root);
img.src = 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(xml);
await img.decode();
canvas.getContext('2d').drawImage(img, 0, 0, canvas.width, canvas.height);
return canvas.toDataURL().split(',')[1];
