// Run in WebKit's client world. Keep the page's CSP and script settings
// independent of any metadata in the host document.
const parsed = document.implementation.createHTMLDocument('');
parsed.documentElement.innerHTML = markup;
if (figure) {
  // A host supplies a checked document, including its own CSS and SVG.
  // Reject active content before moving anything into the live page.
  if (!parsed.body || (!parsed.body.childElementCount && !parsed.body.textContent.trim())) return false;
  if (parsed.querySelectorAll('*').length > 4096 ||
      parsed.querySelector('script, link, base, iframe, object, embed, form, img, video, audio, [src], [href], [autofocus], [contenteditable]'))
    return false;
  for (const input of parsed.querySelectorAll('input')) {
    if (!['range', 'checkbox', 'radio'].includes(input.type)) return false;
  }
}
document.head.append(...parsed.head.querySelectorAll('style'));
document.body.replaceWith(parsed.body);

bindRanges(document);
return true;
