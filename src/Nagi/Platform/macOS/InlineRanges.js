// Initialize both the grid snapshot and its live WebKit view before layout.
function bindRanges(root) {
  // Resolve each binding once. No document text becomes a selector or script.
  function targets(selector, attribute) {
    const groups = new Map();
    for (const node of root.querySelectorAll(selector)) {
      const id = node.getAttribute(attribute);
      if (!groups.has(id)) groups.set(id, []);
      groups.get(id).push(node);
    }
    return groups;
  }
  const outputs = targets('output[for]', 'for');
  const bars = targets('[data-bar]', 'data-bar');
  for (const input of root.querySelectorAll('input[type="range"][id]')) {
    function update() {
      for (const output of outputs.get(input.id) || []) {
        const value = input.valueAsNumber * Number(output.dataset.factor || 1);
        if (Number.isFinite(value)) output.textContent = Number(value.toFixed(3)).toLocaleString();
      }
      const min = Number(input.min || 0);
      const percent = 100 * (input.valueAsNumber - min) / Math.max(0.001, Number(input.max || 100) - min);
      for (const bar of bars.get(input.id) || []) bar.style.width = Math.max(0, Math.min(100, percent)) + '%';
    }
    input.addEventListener('input', update);
    update();
  }
}
