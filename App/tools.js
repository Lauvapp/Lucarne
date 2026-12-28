// Outils de Lucarne sur la page d'une vidéo. Exécuté à part du code de YouTube, qui ne voit pas ces variables.
const video = () => document.querySelector('#movie_player video');
const inAd = () => !!document.querySelector('#movie_player.ad-showing');
const pageID = () => location.pathname === '/watch' ? new URLSearchParams(location.search).get('v') : null;
const send = m => webkit.messageHandlers.lucarne.postMessage(m);

function toast(text) {
  document.getElementById('lucarne-toast')?.remove();
  const box = document.createElement('div');
  box.id = 'lucarne-toast';
  box.append(text);
  document.getElementById('movie_player')?.append(box);
  setTimeout(() => box.remove(), 5000);
}

function button(label, help, run) {
  const b = document.createElement('button');
  b.textContent = label;
  if (help) b.title = help;
  b.addEventListener('click', run);
  return b;
}

const savedRate = () => Number(localStorage.getItem('lucarne-rate')) || 1;
function setRate(r) {
  r = Math.min(4, Math.max(0.25, Math.round(r * 100) / 100));
  localStorage.setItem('lucarne-rate', r);
  const v = video();
  if (v && !inAd()) v.playbackRate = r;
  refresh();
}

function capture() {
  const v = video();
  if (!v || !v.videoWidth) return;
  const c = document.createElement('canvas');
  c.width = v.videoWidth; c.height = v.videoHeight;
  try {
    c.getContext('2d').drawImage(v, 0, 0);
    send({ type: 'capture', png: c.toDataURL('image/png').split(',')[1] });
  } catch { toast('Cette vidéo ne permet pas la capture'); }
}

function pip() {
  const v = video();
  if (v) v.webkitSetPresentationMode(v.webkitPresentationMode === 'picture-in-picture' ? 'inline' : 'picture-in-picture');
}

let downloadText = 'Télécharger';
function downloadLabel(text) {
  downloadText = text;
  if (downloadButton) downloadButton.textContent = text;
}

let bar, rateButton, loopButton, pipButton, downloadButton;
function build() {
  bar = document.createElement('div');
  bar.id = 'lucarne-bar';
  rateButton = button('1×', 'Revenir à la vitesse normale', () => setRate(1));
  loopButton = button('Boucle', 'Relire la vidéo en boucle', () => { const v = video(); if (v) v.loop = !v.loop; refresh(); });
  const speed = document.createElement('span');
  speed.append(button('−', 'Ralentir', () => setRate((video()?.playbackRate || 1) - 0.25)), rateButton,
               button('+', 'Accélérer', () => setRate((video()?.playbackRate || 1) + 0.25)));
  pipButton = button('Mini-lecteur flottant', 'Garder la vidéo au-dessus des autres fenêtres', pip);
  downloadButton = button(downloadText, 'Enregistrer la vidéo en MP4 ou le son en MP3', () => send({ type: 'download', id: pageID() }));
  bar.append(speed, loopButton, pipButton, button('Capture', "Enregistrer l'image affichée", capture), downloadButton);
}

function refresh() {
  if (!bar) return;
  const v = video();
  const set = (b, on) => b.setAttribute('aria-pressed', on);
  rateButton.textContent = (v?.playbackRate || 1).toLocaleString('fr') + '×';
  set(rateButton, !!v && v.playbackRate !== 1);
  set(loopButton, !!v?.loop);
  pipButton.hidden = !v?.webkitSupportsPresentationMode?.('picture-in-picture');
}

// YouTube reconstruit parfois la page : la barre est remise en place si elle a disparu.
function place() {
  const below = document.querySelector('ytd-watch-flexy #below');
  if (!pageID() || !below || !video()) return;
  if (!bar) build();
  if (bar.parentElement !== below) below.prepend(bar);
  refresh();
}

if (location.hostname === 'www.youtube.com') {
  const s = document.createElement('style');
  s.textContent = `
    #lucarne-bar { display: flex; flex-wrap: wrap; gap: 8px; margin: 12px 0 4px; font: 500 13px -apple-system, sans-serif; }
    #lucarne-bar span { display: inline-flex; border-radius: 8px; overflow: hidden; }
    #lucarne-bar span button { border-radius: 0; }
    #lucarne-bar button { font: inherit; color: #0f0f0f; border: 0; border-radius: 8px; padding: 7px 12px;
      background: rgba(0,0,0,.07); cursor: pointer; }
    html[dark] #lucarne-bar button { color: #f1f1f1; background: rgba(255,255,255,.12); }
    #lucarne-bar button:hover { filter: brightness(1.2); }
    #lucarne-bar button[hidden] { display: none; }
    html #lucarne-bar button[aria-pressed="true"] { background: #e6002e; color: #fff; }
    #lucarne-toast { position: absolute; right: 16px; bottom: 76px; z-index: 3000; display: flex; gap: 12px; align-items: center;
      padding: 10px 14px; border-radius: 10px; background: rgba(20,20,20,.92); color: #fff; font: 500 14px -apple-system, sans-serif; }`;
  document.documentElement.append(s);
  // Ces événements ne remontent pas dans la page : on les écoute à la descente.
  const onVideo = f => e => { if (e.target === video()) f(e.target); };
  document.addEventListener('ratechange', onVideo(refresh), true);
  // Une fois par vidéo, et après une pub : ensuite, la vitesse choisie dans le menu de YouTube est respectée.
  let rated;
  document.addEventListener('playing', onVideo(v => {
    if (inAd()) { rated = null; return; }
    const now = pageID() + v.currentSrc;
    if (rated !== now && v.playbackRate === 1) v.playbackRate = savedRate();
    rated = now;
  }), true);
  // Nouvelle vidéo : la colonne des suggestions repart du haut.
  document.addEventListener('yt-navigate-finish', () => document.querySelector('ytd-watch-flexy #secondary')?.scrollTo(0, 0));
  setInterval(place, 1000);
}
