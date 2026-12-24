## 0.1.1

* Set English as the default `README.md` for `pub.dev` and moved the Chinese
  guide to `README_zh.md`.
* Fixed a Dart 3.14 `unawaited_return_in_try_block` static analysis warning in
  `DartZipArchiveExtractor.extractFromFile`.

## 0.1.0

* Initial release of `nordic_dfu_flutter`.
* Pure Dart implementation with zero third-party runtime dependencies.
* Full Legacy DFU (`0x1530`) protocol support, including application-mode jump,
  init packet transmission, PRN flow control, pause/resume/abort, validation,
  and activation.
* Full Secure DFU (`0xFE59`) protocol support, including Buttonless DFU
  (without bonds, with bonds, and optional experimental SDK 12 service),
  alternative advertising name switching, MTU negotiation, object-level
  resumption, CRC-32 validation with retries, and extended error decoding.
* Multi-part distribution package support (SoftDevice, Bootloader,
  SoftDevice + Bootloader, and Application).
* Built-in zero-dependency ZIP archive extractor using `dart:io`
  `ZLibDecoder`, with pluggable `DfuArchiveExtractor` and `DfuBleTransport`
  abstractions.
* Tiered bootloader peripheral selector with support for alternative
  advertising names, address/MAC+1 matching, and DFU UUID / `DfuTarg` fallback
  with RSSI threshold filtering.
* Public API aligned with Nordic Android and iOS DFU SDK concepts, plus
  idiomatic Dart `events` stream and `done` Future on `DfuServiceController`.
