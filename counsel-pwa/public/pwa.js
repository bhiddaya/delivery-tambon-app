// Installation is optional; the browser version remains fully usable.
export function setupPwa({ button, panel, help, getText, enabled }) {
  let deferred = null;
  const standalone = () => matchMedia('(display-mode: standalone)').matches || navigator.standalone === true;
  const ios = () => /iPad|iPhone|iPod/.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
  const nativeInstall = () => typeof navigator.install === 'function';
  const refresh = () => {
    panel.hidden = !enabled() || standalone() || (!deferred && !nativeInstall() && !ios());
    if (help.open && panel.hidden) help.close();
  };
  window.addEventListener('beforeinstallprompt', event => {
    event.preventDefault();
    deferred = event;
    refresh();
  });
  window.addEventListener('appinstalled', () => {
    deferred = null;
    panel.hidden = true;
  });
  button.addEventListener('click', async () => {
    if (deferred) {
      const event = deferred;
      deferred = null;
      panel.hidden = true;
      try {
        await event.prompt();
        await event.userChoice;
      } catch { /* The browser may withdraw eligibility; keep the website usable. */ }
    } else if (nativeInstall()) {
      try { await navigator.install(); } catch { /* Dismissal leaves the website usable. */ }
    } else if (ios()) {
      help.querySelector('p').textContent = getText('pwaIos');
      help.showModal();
    }
  });
  help.querySelector('button').addEventListener('click', () => help.close());
  refresh();
  return { refresh };
}
