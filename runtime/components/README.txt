Windows components are not stored here as files.

Wine Mono, Wine Gecko, DXVK and VKD3D-Proton are part of the GE-Proton backend
(runtime/wine; runtime/dxvk and runtime/vkd3d-proton are links into it).

Microsoft components (Visual C++ runtimes, core fonts, optional .NET 4.8) are
downloaded from their official sources on the building machine by
build/install-components.sh and installed into prefix/. Their installers are
cached in cache/winetricks/. They are never part of an --archive package.
