# shellcheck shell=bash
# Pinned versions and checksums of everything the build downloads.
# Update deliberately; checksums come from the upstream release pages.

# Version of the runner itself (used in release archive names).
RUNNER_VERSION="0.1.0"

# ---- base system (Debian, signatures verified by apt with debian-archive-keyring)
DEBIAN_SUITE="trixie"
DEBIAN_MIRROR="https://deb.debian.org/debian"
DEBIAN_SECURITY_MIRROR="https://security.debian.org/debian-security"
# Newer Mesa (GPU support for recent AMD/Intel) from trixie-backports.
DEBIAN_USE_BACKPORTS_MESA=1

# UTF-8 locales generated into the rootfs (others fall back to C.UTF-8 at runtime).
ROOTFS_LOCALES="en_US en_GB cs_CZ sk_SK de_DE de_AT pl_PL fr_FR es_ES it_IT pt_PT pt_BR nl_NL
 hu_HU ru_RU uk_UA sv_SE da_DK nb_NO fi_FI tr_TR ja_JP zh_CN zh_TW ko_KR"

# ---- backend: GE-Proton (Proton with Wine, DXVK, VKD3D-Proton, dxvk-nvapi bundled)
# https://github.com/GloriousEggroll/proton-ge-custom/releases
PROTON_GE_VERSION="GE-Proton11-16"
PROTON_GE_URL="https://github.com/GloriousEggroll/proton-ge-custom/releases/download/${PROTON_GE_VERSION}/${PROTON_GE_VERSION}-x86_64.tar.gz"
PROTON_GE_SHA512="ea6d7c8b0f9f1bda56d89887674491cdf23f197b23be6c559e932469c47216dd321ca2bc7d12d4f63bc985e2e9b390464749bbb421b7d30026fa4b8fda264822"

# ---- Windows components installed into the default prefix by
# build/install-components.sh (winetricks verbs; downloaded from official
# Microsoft sources on the building machine, never shipped by this project).
#   vcrun2022 = Visual C++ 2015-2022 (x64 + x86), corefonts = Arial, Times New
#   Roman, Courier New, Verdana, ... (Microsoft "Core fonts for the Web").
# Wine Mono, Wine Gecko, DXVK, VKD3D-Proton are part of GE-Proton itself.
WINDOWS_COMPONENTS="vcrun2022 vcrun2013 vcrun2012 vcrun2010 vcrun2008 corefonts"
# Installed by build/release.sh unless --no-dotnet48 is given.
RELEASE_EXTRA_COMPONENTS="dotnet48"
