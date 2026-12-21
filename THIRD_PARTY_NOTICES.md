# Third-Party Notices

As of NetXD 2.0.0, `NetXD.app` distributions are built purely from native Swift/C source code and **no longer bundle DJOneHub or libusb**.

## Historical Reference: DJOneHub (NetXD 1.x)

Earlier 1.x distributions of NetXD bundled DJOneHub for macOS by ZenGeekLabs:

- Project: https://github.com/ZenGeekLabs/DJOneHub
- License: PolyForm Noncommercial License 1.0.0
- Required Notice: Copyright iniwex5 (https://github.com/iniwex5/vohive)

If `Vendor/DJOneHub/` is still present in a local source checkout, its original license files (`Vendor/DJOneHub/LICENSE`, `Vendor/DJOneHub/THIRD_PARTY_NOTICES.md`, `Vendor/DJOneHub/licenses/`) remain subject to their respective upstream licenses and are excluded from `NetXD.app` build outputs.
