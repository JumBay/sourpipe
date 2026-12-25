# SourPipe, fork de JB

Fork de [p4t4m/sourpipe](https://github.com/p4t4m/sourpipe) (portage SwiftUI de NewPipe, GPL v3),
dans `JumBay/sourpipe`. Le README décrit l'app ; ce fichier, ce qui est propre au fork.

- **Distants** : `origin` = JumBay/sourpipe, `upstream` = p4t4m/sourpipe. `main` = amont + nos
  changements + ce qui ne concerne que JB (ce fichier, `scripts/jb-iphone.sh`, `tmp/` ignoré).
  Une PR amont part d'une branche tirée de `upstream/main`, sans ces commits-là
  (p4t4m/sourpipe#1, ouverte le 16/12/2026 : Library, nombre d'abonnés, plein écran, luminosité).
- **Commits** : en anglais pour ce qui peut remonter à l'amont, sans `Co-Authored-By`.
- **Tests du cœur** : `swift test` dans `ios/` (léger).
- **Build simulateur** : `iris-mac lourd -- xcodebuild -project ios/SourPipe.xcodeproj -scheme SourPipe -configuration Debug -destination "platform=iOS Simulator,name=iPhone 17 Pro,OS=27.0" -derivedDataPath tmp/dd build CODE_SIGNING_ALLOWED=NO`.
  En Debug, `-openLink <url>` ouvre un lien au lancement (voir `RootView.swift`).
  `-testDownloadPlaylist <url>`, `-testOpenPlaylist YES`, `-testPlayPlaylist YES` et `-testOffline YES`
  (coupe les requêtes de l'app : un simulateur partage le réseau du Mac) prouvent le hors ligne.
- **Hors ligne** : règles dans `Core/Offline.swift` (testées), file dans `DownloadManager`, fichier
  local choisi par `PlayerController.record(for:)`. Qui ajoute à `library.downloadQueue` télécharge.
- **iPhone de JB** : `iris-mac lourd -- sh scripts/jb-iphone.sh` (Release, équipe QNZXB5C2K7,
  identifiant `app.sourpipe.jbm`, celui de l'app déjà installée : la mise à jour garde abonnements
  et historique). L'iPhone doit être branché ou joignable (`xcrun devicectl list devices`).
- **CarPlay** : `ios/SourPipe/CarPlay/` (dessin) et `Core/CarScreens.swift` (contenu, testé). L'icône
  dans la voiture exige le droit `com.apple.developer.carplay-audio`, accordé par Apple sur demande
  (https://developer.apple.com/contact/carplay) et ajouté à un App ID explicite. Pas demandé à ce
  jour : le build iPhone ne le réclame pas, sinon il ne se signerait plus ; une fois accordé, ajouter
  `--carplay` à `jb-iphone.sh` (jamais essayé). Le simulateur, lui, le reçoit toujours
  (`ios/CarPlay.entitlements`, signature `CODE_SIGN_IDENTITY=-` au lieu de `CODE_SIGNING_ALLOWED=NO`).
  L'écran de la voiture n'a jamais été vu : le simulateur iOS 27 refuse un écran CarPlay (« is car
  display: NO ») et CarPlay Simulator veut un iPhone branché, donc le droit. Listes et actions ont été
  essayées le 25/12/2026 par un banc jetable qui touchait les lignes de `CarPlayController`.
  Sans le droit : l'écran « Now Playing », et les actions Siri et Raccourcis
  (`App/PlaybackIntents.swift`), à lancer par une automatisation « CarPlay connects ».
- **Siri** : deux voies. Les raccourcis de `App/PlaybackIntents.swift` (phrases fixes, traduites dans
  `Resources/fr.lproj/AppShortcuts.strings`, une ligne par phrase), sans aucun droit. Et « mets … sur
  SourPipe » (`App/SiriMedia.swift`, SiriKit), qui demande l'option Siri : activée le 25/12/2026 sur
  l'App ID `app.sourpipe.jbm`, avec l'accord de JB ; `jb-iphone.sh` signe avec `ios/Siri.entitlements`
  et passe `SOURPIPE_SIRI=YES`, sans quoi l'app ne demande rien à Siri. Le nouveau Siri d'iOS 27
  (schéma `.audio.playAudio`) n'est pas disponible sur iPhone dans l'UE.
- **Recherche vocale** (`Player/VoiceSearch.swift`) : Siri répond tout de suite, l'app cherche ensuite ;
  un bip en boucle (qui la tient aussi éveillée), l'écran verrouillé et la barre du bas le montrent, un
  échec est dit à voix haute. Ne pas refaire attendre Siri : elle ne montre rien pendant ce temps.
- **Son seul** : YouTube refuse par moments (403) la suite d'un fichier audio, et une
  `AVMutableComposition` joue alors du silence sans erreur. D'où la piste audio du HLS d'abord
  (`Core/HLSMaster.swift`) et le contrôle du dernier octet dans `MediaMerge`.
- **TestFlight** : pas en place. Il faudrait que JB crée la fiche de l'app dans App Store Connect
  (l'API refuse de créer une app). L'App ID explicite existe depuis le 25/12/2026.
- **Extracteur** : `ios/SourPipe/Resources/extractor.jsbundle` est construit depuis NewPipeExtractor
  (`extractor/`, `scripts/`). Un bundle reconstruit (PR hebdomadaire de l'amont) se relit avant
  d'être repris : c'est le seul code tiers précompilé de l'app.
