#!/bin/sh
# Numéro de build : entier qui augmente de 1 quand le code source a changé depuis le build précédent. Compiler une
# seconde plateforme sans modification garde le même numéro.
# Exécuté par la pré-action du schéma, avant la compilation : il écrit BuildNumber.swift. Le compteur est conservé
# dans .build-number (empreinte des sources, numéro, date du build). BuildNumber.swift est exclu de l'empreinte.
set -e

state="${PROJECT_DIR}/.build-number"
counter="${PROJECT_DIR}/RaceBoxStudio/BuildNumber.swift"

hash=$(cd "$PROJECT_DIR" && find RaceBoxStudio "RaceBoxWatch Watch App" Scripts \
    RaceBoxStudio.xcodeproj/project.xcproj RaceBoxStudio.xcodeproj/xcshareddata \
    RaceBoxStudio-iOS-Info.plist RaceBoxWatch-Watch-App-Info.plist \
    -type f ! -name .DS_Store ! -name BuildNumber.swift -print0 \
    | LC_ALL=C sort -z | xargs -0 shasum | shasum | cut -d' ' -f1)

current=$(grep -o 'current = [0-9]*' "$counter" | grep -o '[0-9]*$')
last_hash=""
number=0
stamp=""
if [ -f "$state" ]; then
    read -r last_hash number stamp < "$state" || true
fi

if [ "$hash" != "$last_hash" ]; then
    [ "$current" -gt "$number" ] && number=$current
    number=$((number + 1))
    echo "$hash $number $(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$state"
fi

if [ "$current" != "$number" ]; then
    sed -i '' "s/current = [0-9]*/current = $number/" "$counter"
fi
