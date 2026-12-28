# Third-party notices

OmniMusic is licensed under GPL-3.0-or-later. The following components are used under their own licenses.

| Component                   | Version         | License                   | Source                                         |
| --------------------------- | --------------- | ------------------------- | ---------------------------------------------- |
| sing-box (prebuilt sidecar) | 1.14.11         | GPL-3.0-or-later          | https://github.com/SagerNet/sing-box           |
| Flutter / Dart              | 3.50.3 / 3.14.3 | BSD-3-Clause              | https://github.com/flutter/flutter             |
| flutter_rust_bridge         | 2.13.0          | MIT                       | https://github.com/fzyzcjy/flutter_rust_bridge |
| media_kit / libmpv          | per pub lock    | MIT / LGPL-2.1+ (libmpv)  | https://github.com/media-kit/media-kit         |
| drift                       | per pub lock    | MIT                       | https://github.com/simolus3/drift              |
| audio_service               | per pub lock    | MIT                       | https://github.com/ryanheise/audio_service     |
| Rust crates                 | per Cargo.lock  | MIT / Apache-2.0 (mostly) | crates.io                                      |

The exact dependency versions are pinned in `app/pubspec.lock`, `rust_core/Cargo.lock` and `tools/xtask/Cargo.lock`.
Files under `donors/` and `reference/` are excluded from the repository and are used as read-only architectural references only.
