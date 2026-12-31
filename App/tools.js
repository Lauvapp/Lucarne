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

// Le serpent caché de l'ancien lecteur YouTube : vidéo en pause, ← maintenue, puis ↑.
const arrows = { ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, -1], ArrowDown: [0, 1] };
const cols = 32;
let snake, heldFrom;

function stopSnake() {
  clearInterval(snake?.timer);
  snake?.canvas.remove();
  snake = null;
}

function startSnake() {
  stopSnake();
  const player = document.getElementById('movie_player');
  const canvas = document.createElement('canvas');
  canvas.id = 'lucarne-snake';
  player.append(canvas);
  const rows = Math.max(8, Math.round(cols * player.clientHeight / player.clientWidth) || 18);
  snake = { canvas, rows, body: [0, 1, 2, 3].map(i => [cols / 2, (rows >> 1) + i]), dir: arrows.ArrowUp, turns: [], score: 0, over: false };
  snake.food = freeCell();
  snake.timer = setInterval(stepSnake, 110);
  drawSnake();
}

const same = (a, b) => a[0] === b[0] && a[1] === b[1];
function freeCell() {
  const free = [];
  for (let x = 0; x < cols; x++) for (let y = 0; y < snake.rows; y++) if (!snake.body.some(c => same(c, [x, y]))) free.push([x, y]);
  return free[Math.floor(Math.random() * free.length)];
}

function stepSnake() {
  const s = snake;
  s.dir = s.turns.shift() ?? s.dir;
  // Il traverse les bords : seul son corps l'arrête.
  const head = [(s.body[0][0] + s.dir[0] + cols) % cols, (s.body[0][1] + s.dir[1] + s.rows) % s.rows];
  const ate = same(head, s.food);
  if (!ate) s.body.pop();
  if (s.body.some(c => same(c, head))) s.over = true;
  else {
    s.body.unshift(head);
    if (ate) { s.score++; s.food = freeCell(); s.over = !s.food; }
  }
  if (s.over) clearInterval(s.timer);
  drawSnake();
}

function drawSnake() {
  const { canvas, rows, body, food, score, over } = snake, ctx = canvas.getContext('2d');
  const w = canvas.clientWidth, h = canvas.clientHeight;
  canvas.width = w * devicePixelRatio; canvas.height = h * devicePixelRatio;
  ctx.scale(devicePixelRatio, devicePixelRatio);
  const dot = ([x, y], color) => {
    ctx.fillStyle = color;
    ctx.beginPath();
    ctx.arc((x + .5) * w / cols, (y + .5) * h / rows, Math.min(w / cols, h / rows) * .4, 0, 7);
    ctx.fill();
  };
  if (food) dot(food, '#ff0033');
  body.forEach(c => dot(c, '#fff'));
  const text = (t, y, size) => { ctx.font = `600 ${size}px -apple-system, sans-serif`; ctx.fillText(t, w / 2, y); };
  ctx.fillStyle = '#fff'; ctx.textAlign = 'center';
  text('Score : ' + score, 36, 20);
  if (over) { text('Perdu !', h / 2 - 10, 32); text('Entrée pour rejouer, Échap pour quitter', h / 2 + 24, 16); }
}

function snakeKey(e) {
  if (e.metaKey || e.ctrlKey || e.altKey || e.target.isContentEditable || e.target.matches?.('input, textarea, select')) return;
  const turn = arrows[e.key];
  if (snake) {
    if (e.key === 'Escape') stopSnake();
    else if (e.key === 'Enter' && snake.over) startSnake();
    else if (!turn) return;
    // Un virage à la fois, jamais de demi-tour. Deux d'avance au plus, pour les virages serrés.
    else if (!turn[0] !== !(snake.turns.at(-1) ?? snake.dir)[0] && snake.turns.length < 2) snake.turns.push(turn);
  } else {
    const v = video();
    if (e.key === 'ArrowLeft') heldFrom ??= v?.currentTime;
    if (e.key !== 'ArrowUp' || heldFrom === undefined || !v?.paused || inAd() || !pageID()) return;
    // ← a fait reculer la vidéo.
    v.currentTime = heldFrom;
    startSnake();
  }
  e.preventDefault();
  e.stopImmediatePropagation();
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
      padding: 10px 14px; border-radius: 10px; background: rgba(20,20,20,.92); color: #fff; font: 500 14px -apple-system, sans-serif; }
    #lucarne-snake { position: absolute; inset: 0; width: 100%; height: 100%; z-index: 3000; background: rgba(0,0,0,.6); pointer-events: none; }
    #movie_player:has(#lucarne-snake) .ytp-chrome-bottom { visibility: hidden; }`;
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
  // Avant YouTube, qui réglerait le volume avec les flèches.
  addEventListener('keydown', snakeKey, true);
  addEventListener('keyup', e => { if (e.key === 'ArrowLeft') heldFrom = undefined; }, true);
  addEventListener('blur', () => { heldFrom = undefined; });
  document.addEventListener('play', onVideo(stopSnake), true);
  document.addEventListener('yt-navigate-finish', stopSnake);
  setInterval(place, 1000);
}
