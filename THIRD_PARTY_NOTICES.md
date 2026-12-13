# Third-party components

Wii WBFS is authored by Yura Menschikov and licensed under GPL-2.0-only.
`scripts/build.sh` verifies the upstream archives and assets before assembling the application.

| Component | Used for | Upstream source |
| --- | --- | --- |
| Wiimms ISO Tools 3.05a, by Wiimm (GPL-2.0) | Wii ISO conversion and WBFS handling | [Project and downloads](https://wit.wiimm.de/) · [Sources](https://github.com/Wiimm/wiimms-iso-tools) |
| nodtool 2.0.0-alpha.12, by Luke Street and contributors (MIT or Apache-2.0) | RVZ decoding on macOS and Windows | [Pinned source and licenses](https://github.com/encounter/nod/tree/v2.0.0-alpha.12) · [Release binaries and dependency sources](https://github.com/encounter/nod/releases/tag/v2.0.0-alpha.12) |
| X-Channel Manager Wii, by Hackerman696 (GPL-2.0-only) | Wii channel assembly and validation | [Pinned source](https://github.com/Hackerman696/x-channel-manager-wii/tree/405d74457684bac8194179b2c88f6eeb6a1ced78) · [Upstream notices](https://github.com/Hackerman696/x-channel-manager-wii/blob/405d74457684bac8194179b2c88f6eeb6a1ced78/THIRD_PARTY_NOTICES.md) |
| WiiGSC 1.1 ModMii Edition, by XFlak and Ingunar, based on work by WiiCrazy / I.R.on | Channel template and GX/CFG SD/USB forwarders, including DacoTaco’s OpenDolBoot / nboot | [WiiGSC release and source](https://github.com/modmii/WiiGSC/releases/tag/1.1) · [OpenDolBoot](https://github.com/DacoTaco/OpenDolBoot) |
| USB Loader GX (GPL-2.0) | Standard banner from the published UNEO forwarder | [Source](https://github.com/wiidev/usbloadergx) · [Forwarder asset](https://github.com/wiidev/usbloadergx/blob/0eb2244f711e6ab5eab78518ba236306c362c753/USBLoaderGX_forwarder%5BUNEO%5D.wad) |
| aes-js (MIT) | AES helper used by the channel generator | [Source](https://github.com/ricmoo/aes-js/tree/v3.1.2) |
| esbuild (MIT) | Builds the JavaScriptCore bundle | [Source](https://github.com/evanw/esbuild/tree/v0.27.4) |
| Electron 45.6.1 (MIT and bundled component licenses) | Windows desktop runtime | [Source](https://github.com/electron/electron/tree/v45.6.1) · `LICENSES.chromium.html` in the Windows archive |
| Cygwin runtime and DLLs | Runtime for the Windows build of Wiimms ISO Tools | [Cygwin licensing and sources](https://cygwin.com/licensing.html) · [Wiimms ISO Tools Windows distribution](https://wit.wiimm.de/download.html) |

The macOS library window uses the bundled Node.js 22.23.5 runtime. Its complete license is included in Library/Node-LICENSE. [Node.js source and component licenses](https://github.com/nodejs/node/tree/v22.23.5).
