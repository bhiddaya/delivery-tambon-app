// A native input keeps its accessible placeholder; the visual copy scrolls slowly.
export function setupQuestionHint(input) {
  if (input.closest('.question-entry')) return;
  const style = document.createElement('style');
  style.textContent = `
    .question-entry{position:relative;display:flex;flex:1;min-width:0;align-self:stretch}
    .question-entry input{width:100%;min-width:0}
    .question-entry input::placeholder{color:transparent!important;opacity:0!important}
    .question-hint{position:absolute;inset:0 12px;display:flex;align-items:center;overflow:hidden;pointer-events:none;color:var(--muted);font-size:16px;line-height:1.8}
    .question-hint>span{display:block;flex-shrink:0;width:max-content;white-space:nowrap;animation:nova-question-hint var(--hint-duration,24s) linear infinite;animation-delay:var(--hint-delay,0s)}
    .question-entry:has(input:not(:placeholder-shown)) .question-hint{display:none}
    body[data-font=large] .question-hint{font-size:19px}
    body[data-font=larger] .question-hint{font-size:22px}
    @keyframes nova-question-hint{from{transform:translateX(var(--hint-start,200px))}to{transform:translateX(-100%)}}
    @media(prefers-reduced-motion:reduce){.question-hint>span{animation:none;transform:none;width:100%;overflow:hidden;text-overflow:ellipsis}}
  `;
  document.head.append(style);
  const entry = document.createElement('div');
  entry.className = 'question-entry';
  const hint = document.createElement('div');
  hint.className = 'question-hint';
  hint.setAttribute('aria-hidden', 'true');
  const text = document.createElement('span');
  hint.append(text);
  input.before(entry);
  entry.append(input, hint);
  function reflow() {
    const width = hint.clientWidth;
    const textWidth = text.scrollWidth;
    if (!width || !textWidth) return;
    // Twenty pixels per second, starting with the words already in view.
    text.style.setProperty('--hint-start', `${width}px`);
    text.style.setProperty('--hint-duration', `${(width + textWidth) / 20}s`);
    text.style.setProperty('--hint-delay', `${-width / 20}s`);
  }
  function sync() {
    text.textContent = input.placeholder;
    requestAnimationFrame(reflow);
  }
  new MutationObserver(sync).observe(input, { attributes:true, attributeFilter:['placeholder'] });
  const resize = new ResizeObserver(reflow);
  resize.observe(hint);
  resize.observe(text);
  sync();
}

// Keep the complete greeting readable to assistive technology in one heading.
export function setupGreetingMarquee(heading) {
  const style = document.createElement('style');
  style.textContent = `
    h1.greeting-marquee{overflow:hidden;max-width:100%;white-space:nowrap}
    .greeting-track{display:block;width:max-content;white-space:nowrap;animation:nova-question-hint var(--hint-duration,40s) linear infinite;animation-delay:var(--hint-delay,0s)}
    .greeting-marquee:hover .greeting-track,.welcome-shell:focus-within .greeting-track{animation-play-state:paused}
    .hero-copy>.hero-intro:empty{display:none}
    @media(prefers-reduced-motion:reduce){.greeting-track{animation:none;transform:none;width:100%;white-space:normal}}
  `;
  document.head.append(style);
  let track = null;
  function reflow() {
    if (!track) return;
    const width = heading.clientWidth;
    const textWidth = track.scrollWidth;
    if (!width || !textWidth) return;
    track.style.setProperty('--hint-start', `${width}px`);
    track.style.setProperty('--hint-duration', `${(width + textWidth) / 20}s`);
    track.style.setProperty('--hint-delay', `${-width / 20}s`);
  }
  const resize = new ResizeObserver(reflow);
  resize.observe(heading);
  return {
    refresh(enabled) {
      if (track) resize.unobserve(track);
      track = null;
      heading.classList.toggle('greeting-marquee', enabled);
      if (!enabled) return;
      const text = heading.textContent;
      track = document.createElement('span');
      track.className = 'greeting-track';
      track.textContent = text;
      heading.replaceChildren(track);
      resize.observe(track);
      requestAnimationFrame(reflow);
    }
  };
}
