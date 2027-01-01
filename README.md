# Lucarne

YouTube dans une vraie app Mac (macOS 26 ou plus récent), sans les Shorts ni les posts des chaînes.

Lucarne peut te prévenir des nouvelles vidéos longues des chaînes dont la cloche YouTube est sur « Toutes », tant qu'elle est ouverte.

Projet personnel, sans lien avec YouTube ni Google.

Le code de Lucarne a été entièrement écrit par [Claude](https://claude.com/claude-code), l'IA d'Anthropic, à la demande de Lauvapp.
SponsorBlock, yt-dlp et ffmpeg sont des projets séparés, faits par leurs auteurs.

## Installer

Il faut un Mac sous macOS 26 ou plus récent.

1. Ouvre `Lucarne.pkg`. macOS peut le bloquer, car il n'est pas validé par Apple : va dans
   **Réglages Système > Confidentialité et sécurité**, puis clique sur **Ouvrir quand même**.
2. Coche ce que tu veux en plus de l'app :
   - **SponsorBlock** : passe les sponsors dans les vidéos.
   - **yt-dlp et ffmpeg** : pour le bouton Télécharger. Il faut un Mac Apple Silicon avec [Homebrew](https://brew.sh/fr/).
3. Ouvre **Lucarne** dans Applications.

Pour changer d'avis sur SponsorBlock, relance l'installateur et coche ou décoche la case.

**Mises à jour** : Lucarne cherche une nouvelle version sur GitHub au lancement, puis une fois par jour. Un bandeau la propose ; clique sur
**Installer**, puis suis l'installateur et rouvre l'app.

Pour fabriquer `Lucarne.pkg` depuis le code, avec Xcode 26 ou plus récent : `./installateur.sh`

## Utiliser l'app

Ouvre **Lucarne**, clique sur **Se connecter à YouTube** et connecte-toi. C'est à faire une fois.
Pour te déconnecter : menu **Lucarne > Se déconnecter de YouTube** (Safari n'est pas touché).

Raccourcis : ⌘1 à ⌘6 pour les sections, ⌘F pour chercher, ⌘[ pour revenir, ⌘R pour actualiser.

**Recherche** : dès deux lettres, des aperçus apparaissent sous le champ, avec les chaînes d'abord, puis les vidéos. Un clic ouvre
directement. Le texte tapé est envoyé à YouTube sans ton compte, donc sans remplir ton historique.

## Réglages

Bouton en forme de roue dentée, en haut de la fenêtre (ou ⌘,) : page au démarrage (Accueil par défaut), vidéo qui reste en place pendant que les
suggestions défilent, barre d'outils, SponsorBlock et déconnexion.

## Le lecteur

Une seule barre en Liquid Glass : lecture, temps, ligne de la vidéo, volume, réglages (qualité, vitesse, sous-titres) et plein écran. Le verre suit
la teinte choisie dans Réglages Système > Apparence. Au clavier : C pour les sous-titres, Maj+N pour la vidéo suivante, T pour le mode cinéma. En
plein écran, fais défiler vers le bas pour voir les suggestions. La roue dentée ouvre un menu du Mac, avec les choix de chaque ligne à côté ;
seul le style des sous-titres reste dans le menu de YouTube. Le code est dans `App/PlayerBar.swift`.

## Sous la vidéo

- **− 1× +** : vitesse de 0,25 à 4×, gardée pour les vidéos suivantes. Un clic sur le chiffre revient à 1×.
- **Boucle**, **Capture** (enregistre l'image affichée) et **Mini-lecteur flottant** (la vidéo reste au-dessus des autres fenêtres).

- **Télécharger** : la vidéo en MP4 ou le son seul en MP3, dans la qualité choisie. Le fichier arrive dans Téléchargements.
  Il faut [yt-dlp](https://github.com/yt-dlp/yt-dlp) et ffmpeg, proposés par l'installateur (ou `brew install yt-dlp ffmpeg`). Lucarne
  met yt-dlp à jour toute seule, une fois par jour. Pour le faire à la main : `brew upgrade yt-dlp`. Le compte n'est pas utilisé, donc pas de vidéo privée ou réservée. YouTube
  interdit ces téléchargements dans ses conditions : à garder pour tes vidéos, les vidéos libres ou avec l'accord de l'auteur.

Le code est dans `App/tools.js` et `App/Downloader.swift`.

## SponsorBlock

Lucarne utilise, si tu coches la case à l'installation, la vraie extension [SponsorBlock](https://github.com/ajayyy/SponsorBlock) (version 6.1.7 pour Safari, licence
GPL-3.0, texte dans `LICENSE-SponsorBlock.txt`, fichier d'origine). Ses réglages sont dans le menu **Lucarne → Réglages de SponsorBlock…**. Elle ne se met pas à jour
seule : il faut remplacer `App/SponsorBlockExtension.zip` puis refaire l'installateur.

## Bon à savoir

- **Contenu.** Les boutons du haut et la recherche sont ceux du Mac ; les vidéos viennent des pages de
  youtube.com, avec ta session. Ce que tu regardes compte donc dans ton historique, et les pubs restent celles du site.
- **Liens.** Avant d'ouvrir un autre site dans ton navigateur, Lucarne montre son adresse et demande ton accord.
- **Shorts.** Tout ce qui mène à une page `/shorts/` est masqué, et une telle page est refermée. Un Short rangé dans une
  playlist ou l'historique comme une vidéo normale peut encore apparaître.
- **Posts.** Les posts des chaînes (onglet Posts, anciennement Communauté) sont masqués partout, et leurs pages sont refermées.
- **Si YouTube change son site**, corrige `css` et `navigate` dans `App/SiteView.swift`, `Commun/Suggestions.swift` pour les aperçus ou `Commun/NewVideos.swift` pour les notifications.
- **Session.** Elle est gardée sur ce Mac, dans les données web de Lucarne. Le mot de passe n'est jamais enregistré par l'app.

## Modifier l'app

Ouvre `Lucarne.xcodeproj` dans Xcode, puis ⌘R pour lancer et ⌘U pour tester. L'argument `--demo` montre l'interface
native avec des vidéos d'exemple.

## Autre méthode de connexion : Google Cloud

Interface entièrement native, mais sans historique, recommandations ni « À regarder plus tard », et avec un quota quotidien.
Sur <https://console.cloud.google.com> : crée un projet, active **YouTube Data API v3**, configure l'écran de consentement
(audience **Externe**, puis **Publier**), crée un client OAuth de type **iOS** avec le bundle `fr.lucarne.app`, et colle son
ID client dans l'écran d'accueil de Lucarne.
