#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
source_root="${SPINEVIEWER_SOURCE:-../../SpineViewer}"
source_root="$(cd "$source_root" && pwd)"
mkdir -p Generated
for version in 34 35 36 37 38; do
    { printf '#define V%s\n' "$version"; sed "s/RUNTIME_VERSION/$version/g" Runtime.cs.in; } > "Generated/Runtime$version.cs"
    sed "s/SharpJson/SharpJson$version/g" "$source_root/SpineRuntimes/SpineRuntime$version/Json.cs" > "Generated/Json$version.cs"
done
"${SPINE_DOTNET:-dotnet}" publish Legacy.csproj -c Release -r osx-arm64 "-p:SpineViewerSource=$source_root" "$@"
