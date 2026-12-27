# Scoop-EcoPaste

[![CI](https://github.com/ayangweb/Scoop-EcoPaste/actions/workflows/ci.yml/badge.svg)](https://github.com/ayangweb/Scoop-EcoPaste/actions/workflows/ci.yml)

Scoop bucket for [EcoPaste](https://github.com/ayangweb/EcoPaste), a clipboard manager that remembers what you copy.

## Install

```powershell
scoop bucket add scoop-ecopaste https://github.com/ayangweb/Scoop-EcoPaste
scoop install ecopaste
```

Update:

```powershell
scoop update ecopaste
```

Uninstall:

```powershell
scoop uninstall ecopaste
```

EcoPaste stores clipboard history and settings in `%LOCALAPPDATA%\com.ayangweb.eco-paste`. Uninstalling keeps that data.

## Manifest updates

`bucket/ecopaste.json` is updated automatically by [`.github/workflows/update-manifest.yml`](.github/workflows/update-manifest.yml) from the latest stable EcoPaste release that includes the portable Windows executables (`ecopaste-<version>-windows-x64.exe`, `ecopaste-<version>-windows-arm64.exe`) and their `.sha256` files. Releases before the portable executables are published (v2.4.0 and earlier) are skipped until a release provides them.
