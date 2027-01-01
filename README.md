# Prism Metal

An interactive, progressive path tracer for Apple silicon, in Swift and Metal Shading Language 3.0. The package has a library, a command-line renderer and a SwiftUI studio app for macOS 14 and iOS 17.

[![CI](https://github.com/yassinsolim/prism-metal/actions/workflows/ci.yml/badge.svg)](https://github.com/yassinsolim/prism-metal/actions/workflows/ci.yml)

| Cornell Box | Obsidian & Chrome |
|---|---|
| ![Cornell box with a gold cube and a glass sphere](docs/cornell.png) | ![Chrome spheres and a glass prism between two neon tubes](docs/gallery.png) |
| **Automotive Studio** | **Infinite Spheres** |
| ![Low-poly sports car under softbox lights](docs/automotive.png) | ![Field of spheres with a shallow depth of field](docs/spheres.png) |

Rendered by the CI job's Metal GPU at 2048 samples per pixel, with the denoiser on. All four scenes are generated in code.

## What it does

- **Geometry:** triangles and spheres in a bounding volume hierarchy built with the surface area heuristic.
- **Materials:** Lambertian diffuse, GGX metal and gloss, glass with Snell refraction and Schlick Fresnel, and emitters.
- **Light transport:** 1 to 8 bounces, area lights sampled directly with multiple importance sampling, Russian roulette.
- **Camera:** thin lens with adjustable aperture and focus distance.
- **Output:** running-mean accumulation in 32-bit float, an optional edge-preserving firefly filter, ACES filmic tonemapping and sRGB encoding.

Glass shadows are caustics found by chance, so they take the most samples to clean up.

## Studio app

<img src="docs/mac.png" width="660" alt="The studio app on macOS"> <img src="docs/iphone.png" width="202" alt="The studio app on iPhone">

Drag to orbit, pinch or scroll to zoom. The picture restarts at half resolution while the camera moves and refines up to 4096 samples per pixel when it stops. Sliders set the bounce limit, aperture, focus distance, exposure and glass index of refraction. Export PNG saves the current picture.

```sh
brew install xcodegen
xcodegen generate
open PrismMetal.xcodeproj
```

Choose `PrismMetalApp_macOS` or `PrismMetalApp_iOS`. Running on a device needs your own signing team.

## Command line

```sh
swift build -c release
.build/release/prism-metal-cli render --scene cornell --spp 64 --width 512 --height 512 --out render.ppm
.build/release/prism-metal-cli render --scene spheres --spp 1024 --aperture 0.12 --denoise --out spheres.png
.build/release/prism-metal-cli verify --require-gpu
```

Scenes are `cornell`, `gallery`, `automotive` and `spheres`. `--cpu` renders with the reference tracer. On Linux the package builds without Metal, and `render` writes PPM files on the CPU.

## Library

```swift
import PrismMetalCore

let renderer = try MetalRenderer()
let scene = ScenePreset.cornell.makeScene()
let film = try renderer.trace(scene, camera: scene.camera, settings: TraceSettings(),
                              size: PixelSize(512, 512), samples: 256)
try renderer.develop(film, display: DisplaySettings(denoise: true)).write(to: url)
```

For a live view, use `makeScene`, `makeAccumulator`, `encodeSample` and `encodePresent`, as `ViewportRenderer.swift` does.

## Verification

`ReferenceTracer` is a CPU path tracer with the same operations in the same order as the kernels. `verify` and the tests require:

- identical random numbers from 4,096 generators
- identical closest hits (distance, primitive and normal) for 10,000 rays in each scene
- identical radiance for every pixel of every scene, also with a different lens, glass and bounce limit
- tonemapped output within 0.00001, because `pow` rounds differently on the two platforms

Separate tests check the physics without the reference: the hierarchy against brute force, light from a square and a sphere against their analytic values, GGX reflectance against its closed form, energy conservation in a uniform environment, and the colour the Cornell box walls cast on the white surfaces.

CI runs all of this on the virtual Apple GPU of a GitHub `macos-15` runner, both with kernels compiled at run time and with a precompiled `.metallib`. It also builds both apps and runs UI tests in the iOS simulator. That shows the results are correct, not how fast they are: **nothing here has been timed or run on a physical Mac or iPhone.** Bit-identical results need fast math off, which the package and the Xcode project both set.

## Limits

- Scenes are built in code. There is no model import and there are no textures.
- GGX is single-scattering, so rough metal is darker than it should be.
- Glass is smooth and absorbs nothing inside; its tint applies at each surface.

## License

MIT
