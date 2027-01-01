import WebKit

extension WKWebView {
    /// Le lecteur de YouTube réduit à une seule barre en Liquid Glass. Ses propres commandes sont gardées et rangées, pour ne perdre
    /// ni les chapitres, ni les aperçus, ni les repères de SponsorBlock.
    func usePlayerBar() {
        // WebKit n'offre pas de réglage public pour le verre : si une version de macOS retire celui-ci, la barre est grise, sans plantage.
        if responds(to: Selector(("_setUseSystemAppearance:"))) { setValue(true, forKey: "useSystemAppearance") }
        let c = configuration.userContentController
        c.addScriptMessageHandler(GlassTint(), contentWorld: .page, name: "tint")
        c.addScriptMessageHandler(PlayerMenu(), contentWorld: .page, name: "menu")
        c.addUserScript(WKUserScript(source: """
        if (location.hostname === 'www.youtube.com') {
          const s = document.createElement('style'); s.textContent = `\(Self.barCSS)`;
          document.documentElement.appendChild(s);
          \(Self.barJS)
        }
        """, injectionTime: .atDocumentStart, forMainFrameOnly: true))
    }

    /// Dépend de la structure du site : à revoir ici si YouTube la change.
    private static let barCSS = """
    #movie_player {
      .ytp-left-controls > :not(.ytp-play-button, .ytp-volume-area, .ytp-time-display),
      .ytp-right-controls > :not(.ytp-right-controls-left, .ytp-right-controls-right, .ytp-settings-button, .ytp-fullscreen-button),
      .ytp-right-controls-left > :not(.ytp-settings-button), .ytp-right-controls-right > :not(.ytp-fullscreen-button),
      .ytp-time-contents > :not(.ytp-time-current, .ytp-time-duration),
      .ytp-gradient-bottom, .ytp-heat-map-container, yt-player-quick-action-buttons, .ytp-fullscreen-grid-expand-button { display: none !important; }
      /* before et after : la largeur prise par les boutons, de chaque côté de la ligne. */
      .ytp-chrome-bottom { --before: 120px; --after: 202px; --volume: 0px; container-type: inline-size; height: 48px !important; bottom: 12px !important; }
      .ytp-chrome-bottom:has(.ytp-volume-area:hover, .ytp-volume-slider-active) { --volume: 71px; }
      /* En direct, YouTube compte depuis le début de la diffusion, parfois des jours : il ne reste que « En direct ». */
      .ytp-chrome-bottom:has(.ytp-time-display.ytp-live) { --before: 132px; --after: 140px; .ytp-volume-area { margin-left: auto !important; } }
      .ytp-time-display.ytp-live :is(.ytp-time-current, .ytp-time-duration) { display: none; }
      .ytp-chrome-bottom::before { content: ''; position: absolute; inset: 0; border-radius: 24px; background: rgb(28 28 30 / .6); }
      .ytp-chrome-controls { position: relative; z-index: 1; height: 48px !important; padding: 0 6px; box-sizing: border-box; align-items: center; }
      :is(.ytp-left-controls, .ytp-right-controls, .ytp-right-controls-left, .ytp-right-controls-right,
          .ytp-time-display, .ytp-time-wrapper, .ytp-time-contents) { display: contents !important; }
      :is(.ytp-play-button, .ytp-volume-area, .ytp-settings-button, .ytp-fullscreen-button) {
        flex: none; height: 40px !important; margin: 0 !important; background: none !important; }
      :is(.ytp-settings-button, .ytp-fullscreen-button) { width: 40px !important; }
      :is(.ytp-time-current, .ytp-time-duration) { width: 62px; text-align: center; font-weight: 600; font-variant-numeric: tabular-nums; text-shadow: 0 0 4px rgb(0 0 0 / .6); }
      .ytp-time-current { order: 1; }
      .ytp-time-duration { order: 2; margin-left: auto; }
      .ytp-volume-area { order: 3; }
      .ytp-settings-button { order: 4; }
      .ytp-fullscreen-button { order: 5; }
      /* YouTube fixe la longueur de la ligne en pixels : on la raccourcit d'un bloc, et le script plus bas corrige la souris. */
      .ytp-progress-bar-container { --k: tan(atan2(100cqw - var(--before) - var(--after) - var(--volume), 100cqw)); z-index: 2; bottom: 21px !important; left: 0;
        transform-origin: 0 50%; transform: translateX(var(--before)) scaleX(var(--k)); transition: transform .2s; }
      .ytp-progress-list { background: rgb(255 255 255 / .3); box-shadow: 0 0 3px rgb(0 0 0 / .4); }
      .ytp-scrubber-button { scale: calc(1 / var(--k)) 1; }
      .ytp-fine-scrubbing-container { transform-origin: 0 50%; transform: scaleX(calc(1 / var(--k))) translateX(calc(-1 * var(--before))); }
      &[data-lucarne-menu] .ytp-settings-menu { opacity: 0 !important; }
      .ytp-tooltip-progress-bar-style { left: var(--lucarne-mouse) !important; translate: -50%; }
    }
    @supports (-apple-visual-effect: -apple-system-glass-material) {
      #movie_player .ytp-chrome-bottom::before, #movie_player .ytp-settings-menu {
        /* Mesuré sur le verre de macOS : il ne s'assombrit qu'à partir de la moitié du réglage. */
        background: rgb(18 18 18 / calc(max(0, var(--lucarne-tint, 0) - .5) * .94)) !important; color-scheme: dark; -apple-visual-effect: -apple-system-glass-material; }
    }
    """

    private static let barJS = """
    // YouTube place la souris comme si la ligne avait gardé sa longueur : on lui donne la position qu'il attend.
    let dragging = false, last;
    // Tous les événements comptent : YouTube la lit aussi quand la souris sort d'un élément de la ligne.
    for (const type of ['click', ...['down', 'move', 'up', 'over', 'out', 'enter', 'leave'].flatMap(t => ['pointer' + t, 'mouse' + t])]) {
      addEventListener(type, e => {
        const bar = document.querySelector('#movie_player .ytp-progress-bar'), on = !!bar?.contains(e.target);
        if (type.endsWith('down')) dragging = on;
        if (!on && !dragging) return;
        if (type === 'mouseup') dragging = false;
        const r = bar.getBoundingClientRect(), x = e.clientX, moved = (x - r.x) * (bar.offsetWidth / r.width - 1);
        const player = bar.closest('#movie_player');
        player.style.setProperty('--lucarne-mouse', x - player.getBoundingClientRect().x + 'px');
        for (const k of ['x', 'clientX', 'pageX']) Object.defineProperty(e, k, { value: e[k] + moved });
        last = e; // Sans référence, WebKit pourrait jeter l'événement corrigé avant que YouTube le lise.
      }, true);
    }
    // La souris revient sur la page : le réglage de macOS a pu changer entre-temps.
    const tint = async () => document.documentElement.style.setProperty('--lucarne-tint', await webkit.messageHandlers.tint.postMessage(null));
    tint(); document.documentElement.addEventListener('mouseenter', tint);

    // La roue dentée : le menu de YouTube s'ouvre sans être vu, on le lit, et macOS l'affiche avec ses sous-menus à côté.
    addEventListener('click', async e => {
      const gear = e.target.closest?.('#movie_player .ytp-settings-button'), player = gear?.closest('#movie_player');
      const mine = 'data-lucarne-menu', busy = player?.hasAttribute(mine), menu = () => player.querySelector('.ytp-settings-menu');
      // Nos propres clics passent, comme celui qui referme un menu laissé à YouTube.
      if (!gear || (busy ? !e.isTrusted : menu()?.offsetHeight)) return;
      e.preventDefault(); e.stopImmediatePropagation();
      if (busy) return;
      const text = e => e?.innerText.trim().replace(/\\s+/g, ' ') ?? '', label = row => text(row.querySelector('.ytp-menuitem-label') ?? row);
      const panel = () => [...menu().querySelectorAll('.ytp-panel')].at(-1);
      const rows = () => ['.ytp-menuitem', '.ytp-panel-options'].flatMap(s => [...panel().querySelectorAll(s)]);
      const actions = [], item = (name, kind, on, run) => ({ name, kind, on, id: actions.push(run) - 1 });
      // Le style des sous-titres se règle en regardant la vidéo : il reste dans le menu de YouTube.
      const choose = path => () => path.every((name, i) => {
        const row = rows().find(r => label(r) === name);
        if (i && row?.matches('[aria-haspopup=true], .ytp-panel-options')) player.removeAttribute(mine);
        row?.click();
        return row;
      });
      const read = path => rows().map(r => item(label(r), r.getAttribute('role'), r.ariaChecked === 'true', choose([...path, label(r)])));
      const fill = (it, row) => {
        if (row.ariaHasPopup !== 'true') return;
        it.value = text(row.querySelector('.ytp-menuitem-content'));
        row.click();
        it.items = read([it.name]);
        if (panel().querySelector('.ytp-speedslider')) {
          // Lucarne change aussi la vitesse directement sur la vidéo, sans que YouTube le sache.
          const video = player.querySelector('video'), times = r => r.toLocaleString(document.documentElement.lang || 'fr') + '×';
          it.value = times(video.playbackRate);
          it.items = player.getAvailablePlaybackRates().map(r => item(times(r), 'menuitemradio', r === video.playbackRate,
            () => { player.setPlaybackRate(r); video.playbackRate = r; }));
        }
        // « Traduire automatiquement » est une simple ligne, juste après les pistes : ses langues se lisent sans cliquer dessus.
        const option = (n, o) => player.getOption?.('captions', n, o) ?? [], langs = option('translationLanguages');
        const tracks = [...option('tracklist'), ...option('tracklist', { includeAsr: true })].map(t => t.displayName);
        const end = it.items.findLastIndex(i => tracks.includes(i.name)), next = it.items[end + 1];
        if (langs.length && end > 0 && next?.kind === 'menuitemradio') {
          const now = option('track').translationLanguage?.languageCode;
          next.items = langs.map(l => item(l.languageName, 'menuitemradio', l.languageCode === now, choose([it.name, next.name, l.languageName])));
        }
        panel().querySelector('.ytp-panel-back-button').click();
      };
      player.setAttribute(mine, '');
      // Pas click() : WebKit l'ignore pendant un clic fait au clavier.
      gear.dispatchEvent(new MouseEvent('click', { bubbles: true }));
      let items;
      try { items = read([]); rows().forEach((row, i) => fill(items[i], row)); } catch (error) { items = null; console.error(error); }
      // Illisible, si YouTube le change : son menu, déjà ouvert, reste affiché.
      if (!items?.length) return player.removeAttribute(mine);
      const top = player.querySelector('.ytp-chrome-bottom').getBoundingClientRect().top;
      const id = await webkit.messageHandlers.menu.postMessage({ items, x: gear.getBoundingClientRect().right, y: top });
      actions[id]?.();
      if (!player.hasAttribute(mine)) return;
      if (menu().offsetHeight && gear.ariaExpanded === 'true') gear.click();
      setTimeout(() => player.removeAttribute(mine), 400); // Le temps que YouTube l'efface.
    }, true);
    """
}

/// La teinte du Liquid Glass choisie dans Réglages Système > Apparence, de 0 à 1 : WebKit ne l'applique pas au verre d'une page.
private final class GlassTint: NSObject, WKScriptMessageHandlerWithReply {
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) async -> (Any?, String?) {
        (UserDefaults.standard.double(forKey: "NSGlassTintAmount"), nil)
    }
}

/// Affiche en menu du Mac les lignes lues par le script, et lui rend le numéro de la ligne choisie.
private final class PlayerMenu: NSObject, WKScriptMessageHandlerWithReply {
    private var chosen: Int?

    // Pas en async : le menu bloquerait la file principale tant qu'il est ouvert.
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage, replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        // Les cadres des pubs voient aussi ce canal.
        guard m.frameInfo.isMainFrame, let w = m.webView, let body = m.body as? [String: Any], let items = body["items"] as? [[String: Any]],
              let x = body["x"] as? Double, let y = body["y"] as? Double else { return replyHandler(nil, nil) }
        let menu = menu(items)
        chosen = nil
        menu.popUp(positioning: nil, at: NSPoint(x: x - menu.size.width, y: y - menu.size.height - 8), in: w)
        replyHandler(chosen, nil)
    }

    private func menu(_ items: [[String: Any]]) -> NSMenu {
        let menu = NSMenu()
        for (i, d) in items.enumerated() {
            if i > 0, d["kind"] as? String != items[i - 1]["kind"] as? String { menu.addItem(.separator()) }
            let item = menu.addItem(withTitle: d["name"] as? String ?? "", action: #selector(choose), keyEquivalent: "")
            item.target = self; item.tag = d["id"] as? Int ?? -1; item.state = d["on"] as? Bool == true ? .on : .off
            if let value = d["value"] as? String, !value.isEmpty { item.subtitle = value }
            if let sub = d["items"] as? [[String: Any]], !sub.isEmpty { item.submenu = self.menu(sub) }
        }
        return menu
    }

    @objc private func choose(_ item: NSMenuItem) { chosen = item.tag }
}
