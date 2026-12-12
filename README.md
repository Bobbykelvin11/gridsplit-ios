# GridSplit

Splits a collage (a grid of pictures) into separate full 9:16 pictures. Splitting and enhancing run on your iPhone; AI Expand (optional) uses free Hugging Face Spaces.

- Import collages from Photos or Files, one or many at once.
- Auto-detects the grid (gutters of any color, or plain edges). Rows, columns, the lines and the edge trim can all be adjusted by hand; tiles can be skipped.
- Frame modes: **AI Expand** (default), Smart Crop (Vision keeps the face or person in frame), Fit + Blur, Fit + Color.
- AI Expand (1.2): tiles narrower or wider than 9:16 get matching background generated on the empty sides (left/right or top/bottom) by free ZeroGPU Gradio Spaces, with automatic fallback: multimodalart/flux-fill-outpaint -> fffiloni/diffusers-image-outpaint -> your own Space (optional) -> hugging-apps/qwen-image-21-outpaint. Original-pixel lock: the exact original tile (Real-ESRGAN / Lanczos enlarged, nothing regenerated) is composited back on top with a 6-10 px feather only at the generated edges. Tiles within 5% of 9:16 are simply cropped, with no AI call. Results are cached per tile; Regenerate gives a new variation; failures show the reason and a Retry button (a soft edge-stretch fill is used meanwhile, and the save summary says so). An optional free Hugging Face token (Keychain) gives your own daily ZeroGPU quota.
- Enhance: on-device 4x upscaling with Real-ESRGAN realesr-general-x4v3 (BSD-3-Clause, converted to Core ML in CI). Falls back to Lanczos if the model is not in the build.
- Natural finish: gentle luminance sharpening and very light grain, neutral color. It changes how the picture looks only.
- Export to a "GridSplit" album in Photos (JPEG or HEIC) or as a zip to Files.
- Pictures carry no metadata. GridSplit never writes EXIF, GPS or a camera make or model.

Bundle `com.bobbymedia.gridsplit`, iOS 16+, no extensions, no App Groups. Built unsigned with XcodeGen + `xcodebuild CODE_SIGNING_ALLOWED=NO` on GitHub Actions; install the IPA with Sideloadly, AltStore or SideStore.

Core logic (`Shared/Core`) is Foundation-only and tested with `swift test`.
