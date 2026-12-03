// Installation starts only from an explicit click. Unsupported browsers get instructions.
// LINE, Facebook, Instagram and other in-app windows can never install: send people out to a real browser first.
const IN_APP = /\bLine\/|FBAN|FBAV|Instagram|; wv\)/i;
const NOT_CHROME = /SamsungBrowser|MiuiBrowser|HeyTap|OppoBrowser|VivoBrowser|OPR\/|EdgA|UCBrowser|YaBrowser|; wv\)/;
export function browserKind(agent = '', platform = '', touch = 0) {
  if (IN_APP.test(agent)) return 'inApp';
  if (/iPad|iPhone|iPod/.test(agent) || (platform === 'MacIntel' && touch > 1)) return 'ios';
  return /Android/i.test(agent) ? 'android' : 'desktop';
}
// LINE opens the system browser for ?openExternalBrowser=1; other Android browsers jump straight to Chrome by intent.
export function openOutUrl(href, agent = '') {
  if (!href) return null;
  const url = new URL(href);
  if (/\bLine\//i.test(agent)) {
    url.searchParams.set('openExternalBrowser', '1');
    return url.href;
  }
  const chrome = /Chrome\//.test(agent) && !NOT_CHROME.test(agent);
  if (!/Android/i.test(agent) || chrome) return null;
  return `intent://${url.host}${url.pathname}${url.search}#Intent;scheme=https;package=com.android.chrome;end`;
}

export function setupPwa({ button, panel, help, getText, enabled }) {
  let deferred = null;
  let installed = false;
  let busy = false;
  const displayMode = matchMedia('(display-mode: standalone)');
  const standalone = () => displayMode.matches || navigator.standalone === true;
  const helpKey = () => ({ inApp: 'pwaInApp', ios: 'pwaIos', android: 'pwaAndroid', desktop: 'pwaDesktop' })[
    browserKind(navigator.userAgent || '', navigator.platform, navigator.maxTouchPoints)];
  const refresh = () => {
    panel.hidden = !enabled() || standalone() || installed;
    if (help.open) {
      if (panel.hidden) help.close();
      else help.querySelector('p').textContent = getText(helpKey());
    }
  };
  const showHelp = () => {
    const text = help.querySelector('p');
    text.textContent = getText(helpKey());
    const agent = navigator.userAgent || '';
    const target = openOutUrl(typeof location === 'undefined' ? '' : location.href, agent);
    let out = help.querySelector('.pwa-open');
    if (!out && target) {
      out = document.createElement('button');
      out.type = 'button';
      out.className = 'pwa-open';
      text.after(out);
    }
    if (out) {
      out.hidden = !target;
      out.textContent = getText(/\bLine\//i.test(agent) ? 'pwaOpenBrowser' : 'pwaOpenChrome');
      out.onclick = () => { location.href = target; };
    }
    if (!help.open) help.showModal();
  };
  window.addEventListener('beforeinstallprompt', event => {
    event.preventDefault();
    deferred = event;
    refresh();
  });
  window.addEventListener('appinstalled', () => {
    installed = true;
    deferred = null;
    refresh();
  });
  displayMode.addEventListener?.('change', refresh);
  button.addEventListener('click', async () => {
    if (busy || panel.hidden) return;
    if (!deferred) { showHelp(); return; }
    const event = deferred;
    deferred = null;
    busy = true;
    button.disabled = true;
    try {
      await event.prompt();
      const choice = await event.userChoice;
      if (choice?.outcome === 'accepted') installed = true;
    } catch {
      // The browser can withdraw the prompt; instructions keep the action useful.
      showHelp();
    } finally {
      busy = false;
      button.disabled = false;
      refresh();
    }
  });
  help.querySelector('button').addEventListener('click', () => help.close());
  refresh();
  return { refresh };
}
