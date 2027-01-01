import WebKit

extension WKWebView {
    /// Le lecteur de YouTube réduit à une seule barre en Liquid Glass. Ses propres commandes sont gardées et rangées, pour ne perdre
    /// ni les chapitres, ni les aperçus, ni les repères de SponsorBlock.
    func usePlayerBar() {
        // WebKit n'offre pas de réglage public pour le verre : si une version de macOS retire celui-ci, la barre est grise, sans plantage.
        if responds(to: Selector(("_setUseSystemAppearance:"))) { setValue(true, forKey: "useSystemAppearance") }
        let c = configuration.userContentController
        c.addScriptMessageHandler(GlassTint(), contentWorld: .page, name: "tint")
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
    """
}

/// La teinte du Liquid Glass choisie dans Réglages Système > Apparence, de 0 à 1 : WebKit ne l'applique pas au verre d'une page.
private final class GlassTint: NSObject, WKScriptMessageHandlerWithReply {
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) async -> (Any?, String?) {
        (UserDefaults.standard.double(forKey: "NSGlassTintAmount"), nil)
    }
}
