#!/bin/sh
# Builds the helper and the installer on Linux (needs mono-devel and nsis).
set -e
cd "$(dirname "$0")"
mkdir -p build
mcs -sdk:4.5 -target:winexe -optimize+ -r:System.Windows.Forms.dll -r:System.Drawing.dll \
    -out:build/AllySleepHelper.exe src/AllySleepHelper.cs
(cd src && makensis -V2 installer.nsi)
