# Polycam capture and Gaussian rendering

## Capture and reconstruction

Polycam’s Object mode uses the same capture workflow for two outputs. Photogrammetry produces a textured mesh for editing and fabrication. Gaussian splats prioritize how the capture looks as the camera moves. Its documented video workflow extracts overlapping frames and offers Smart Keyframing to filter blur and redundancy before cloud processing. [Object mode](https://learn.poly.cam/hc/en-us/articles/27425185907348-How-to-Use-Object-Mode) · [Video and Smart Keyframing](https://learn.poly.cam/hc/en-us/articles/30549121659412-How-to-Create-Photogrammetry-and-Gaussian-splats-from-Existing-Images-and-Videos-on-Mobile-and-Web)

Forma’s Object and Space modes save native-resolution camera frames by default. For Object, you start the pass after framing the subject, then let ARKit motion and writer backpressure drive selection or pick frames manually. Every retained image keeps its own intrinsics, pose, and available depth in the RGB-D dataset. The Object mesh is reconstructed on the phone from the ordered images by RealityKit. Use the scan’s Scale control to calibrate a measured distance when preparing a fitted part. [ARKit captured images](https://developer.apple.com/documentation/arkit/arframe/capturedimage) · [RealityKit photogrammetry](https://developer.apple.com/documentation/realitykit/photogrammetrysession)

The shutter behavior follows the capture API. Reading an existing ARKit video frame leaves the still-photo pipeline idle. Space can opt into ARKit’s high-resolution stills, and Object can opt into Apple’s guided photo session. Both controls label the shutter. [ARKit high-resolution capture](https://developer.apple.com/documentation/arkit/arsession/capturehighresolutionframe(completion:)) · [Object Capture configuration](https://developer.apple.com/documentation/realitykit/objectcapturesession/configuration-swift.struct)

## Original images and calibration

Polycam’s Virtual Walkthrough associates original photos with places in a 3D capture. Forma’s captured camera views already use the recorded intrinsics and poses. The new Original Photos browser in 3D Studio also lets you step through the corresponding source sequence, inspect upright previews, and share any original file. The viewer decodes one bounded preview at a time. [Virtual Walkthrough](https://learn.poly.cam/hc/en-us/articles/41099758981524-How-to-Use-Virtual-Walkthrough) · [Reviewing individual source images](https://learn.poly.cam/hc/en-us/articles/45343980999060-How-to-View-and-Download-Object-Mode-Images)

Polycam’s public `polyform` project documents its raw bundle and shows how to convert stored camera poses and intrinsics for other reconstruction tools. Polycam also describes a global optimization step for supported LiDAR captures. Forma’s raw bundle preserves the original measured ARKit poses and exposes them alongside images and depth. [Polycam’s polyform repository](https://github.com/PolyCam/polyform)

The Instant-NGP converter writes one transform per image, derives scale and offset from the bounding box of the cameras, and subtracts the crop from the principal point for corrected images. It uses the first frame’s intrinsics and records sharpness when present. This is why Forma keeps the calibration for each source frame together with its original raster size. [Polycam Instant-NGP converter](https://github.com/PolyCam/polyform/blob/main/polyform/convertors/instant_ngp.py)

## Gaussian preview

Polycam’s public material covers the capture and review workflows. PlayCanvas publishes a renderer architecture for comparison. It uses a GPU compute pass for projection, culling and sorting, and a small raster pass to blend the already-projected splats. [PlayCanvas renderer engineering](https://blog.playcanvas.com/new-in-supersplat-webgpu-and-streaming-bring-huge-performance-wins/)

Forma shipped a direct Metal path after testing both approaches on an Apple M4 Pro. It draws each ellipse as a four-vertex strip and tests the full quad against the viewport before reading its spherical harmonics. This keeps splats whose centers are just outside the viewport if part of the quad can still contribute. Depth order stays exact and stable. The CPU builds all radix histograms in one pass, keeps only packed positions for sorting, and reuses Metal order buffers after the GPU finishes with them. The renderer retains the complete model, native viewport resolution, and every stored spherical harmonic coefficient.

| 400,000 SH3 splats at 1000 × 720 | Previous GPU time | Direct Metal | Separate projection pass |
| --- | ---: | ---: | ---: |
| Smaller projected splats | 2.80 ms | 1.55 ms | 2.22 ms |
| More overlap and larger footprints | 4.49 ms | 3.04 ms | 4.35 ms |

These are GPU command-buffer medians for synthetic scenes. The shipped path differed by at most one 8-bit channel value from the old output across both scenes. The CPU sort produced the same 750,000 indices in a separate benchmark and went from 77.1 ms to 58.3 ms. These measurements cover the Mac renderer and sort. Phone frame rate and physical capture audio require on-device measurements.
