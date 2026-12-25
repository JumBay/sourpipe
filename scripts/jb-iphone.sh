#!/bin/sh
# Fork de JB : construit SourPipe en Release, signé par son équipe (QNZXB5C2K7, clé API App Store
# Connect du Mac, comme Iris), et l'installe sur l'iPhone branché ou joignable par le réseau.
# Identifiant app.sourpipe.jbm : celui de l'app déjà sur l'iPhone de JB (profil générique de
# l'équipe), pour qu'elle soit mise à jour en gardant abonnements et historique.
# À lancer par `iris-mac lourd -- sh scripts/jb-iphone.sh` ; `--no-install` pour le build seul.
# `--carplay` demande le droit CarPlay audio : seulement quand Apple l'a accordé (voir AGENTS.md),
# sinon la signature échoue. Sans l'option : Siri seulement, sans icône dans la voiture.
set -eu
cd "$(dirname "$0")/.."
CONFIG="${CONFIG:-Release}"
BUNDLE_ID=app.sourpipe.jbm
TEAM=QNZXB5C2K7
KEY_ID=4BTFU34L8S
ISSUER_ID=d1117c33-35ec-4760-af37-d53c0d398378
KEY_PATH="$HOME/.appstoreconnect/private_keys/AuthKey_$KEY_ID.p8"
install=true
# Siri : activé sur l'App ID app.sourpipe.jbm (« mets … sur SourPipe »).
ENTITLEMENTS=Siri.entitlements
for option in "$@"; do
  case "$option" in
    --no-install) install=false ;;
    --carplay) ENTITLEMENTS=CarPlay.entitlements ;;
    *) echo "Option inconnue : $option" >&2; exit 2 ;;
  esac
done

DEVICE=
if [ "$install" = true ]; then
  DEVICE=$(xcrun devicectl list devices --hide-headers 2>/dev/null | awk '/iPhone/ && /connected|available/ && /physical/ {for (i = 1; i <= NF; i++) if ($i ~ /^[0-9A-F-]{25,}$/) {print $i; exit}}')
fi
DEST="generic/platform=iOS"
if [ -n "$DEVICE" ]; then
  UDID=$(xcrun devicectl device info details --device "$DEVICE" 2>/dev/null | awk '/udid:/ {print $2; exit}')
  [ -z "$UDID" ] || DEST="id=$UDID"
fi

# Affiché dans Settings > About ; « + » : construit avec des changements pas commités.
COMMIT=$(git rev-parse --short HEAD)
[ -z "$(git status --porcelain)" ] || COMMIT="$COMMIT+"

xcodebuild -project ios/SourPipe.xcodeproj -scheme SourPipe -configuration "$CONFIG" \
  -destination "$DEST" -derivedDataPath tmp/dd-iphone \
  -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
  -authenticationKeyPath "$KEY_PATH" -authenticationKeyID "$KEY_ID" -authenticationKeyIssuerID "$ISSUER_ID" \
  PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID" DEVELOPMENT_TEAM="$TEAM" CODE_SIGN_STYLE=Automatic \
  CODE_SIGN_ENTITLEMENTS="$ENTITLEMENTS" SOURPIPE_SIRI=YES \
  CURRENT_PROJECT_VERSION="$(git rev-list --count HEAD)" \
  SOURPIPE_BUILD_INFO="$COMMIT, $(date '+%Y-%m-%d %H:%M')" \
  build

APP="tmp/dd-iphone/Build/Products/$CONFIG-iphoneos/SourPipe.app"
echo "App : $APP"
if [ "$install" = true ]; then
  if [ -z "$DEVICE" ]; then
    echo "Aucun iPhone joignable (xcrun devicectl list devices) : build terminé sans installation." >&2
    exit 3
  fi
  xcrun devicectl device install app --device "$DEVICE" "$APP"
fi
