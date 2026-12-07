# GridSplit

Splits a collage (a grid of pictures) into separate 9:16 pictures, entirely on your iPhone.

- Import collages from Photos or Files, one or many at once.
- Auto-detects the grid (gutters of any color, or plain edges). Rows, columns, the lines and the edge trim can all be adjusted by hand; tiles can be skipped.
- Frame modes: Smart Crop (Vision keeps the face or person in frame), Fit + Blur, Fit + Color.
- Enhance: on-device 4x upscaling with Real-ESRGAN realesr-general-x4v3 (BSD-3-Clause, converted to Core ML in CI). Falls back to Lanczos if the model is not in the build.
- Natural finish: gentle luminance sharpening and very light grain, neutral color. It changes how the picture looks only.
- Export to a "GridSplit" album in Photos (JPEG or HEIC) or as a zip to Files.
- Pictures carry no metadata. GridSplit never writes EXIF, GPS or a camera make or model.

Bundle `com.bobbymedia.gridsplit`, iOS 16+, no extensions, no App Groups. Built unsigned with XcodeGen + `xcodebuild CODE_SIGNING_ALLOWED=NO` on GitHub Actions; install the IPA with Sideloadly, AltStore or SideStore.

Core logic (`Shared/Core`) is Foundation-only and tested with `swift test`.
