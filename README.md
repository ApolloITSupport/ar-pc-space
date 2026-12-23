# PC Space: AR PC case visualiser for iPhone

A native iOS app (Swift, SwiftUI, ARKit, RealityKit, RoomPlan) that uses the
iPhone's **LiDAR scanner** to place a **true 1:1 scale** PC case in your room
and tell you how much space it takes and whether it fits.

The first product is the **Montech XR WOOD (White)** at Montech's official
**230 (W) × 456 (H) × 475 (D) mm**.

> Accuracy first: every clearance value is labelled **Measured** (live LiDAR),
> **Estimated** (RoomPlan model, long range or degraded tracking) or
> **Not detected** (nothing scanned there). The app never claims to see through
> walls or behind furniture.

---

## Features

| Area | What it does |
|---|---|
| **AR placement** | LiDAR scene mesh with classification, floor and desk detection, a footprint preview at exact size, tap to place, drag the case to move it (settles onto the surface below when released), drag on the ring around it or twist with two fingers to rotate, **snapping** (squares the case up with a nearby wall and pulls a side flush or to its wanted gap, with a haptic tick), a fine-adjust pad (1–50 mm steps along the case's own sides, ±1° turns), align rear to the nearest wall at your wanted gap, reset placement, remove, several products at once. There is **no scale gesture**: models always stay 1:1 |
| **Measurements** | W, H and D labels in mm and cm on 3D dimension lines; clearance lines from each face; left, right, front, rear and above clearances; nearest wall; nearest object; support check (overhanging desk edge); collision check; fit verdict against your wanted clearances |
| **Cleared desk** | On by default: loose items on the surface are ignored, so you can check the fit before clearing them. The desk is found under them from ARKit's fitted plane; walls, shelves and tall furniture still count, and the verdict lists what must be cleared |
| **Measure tool** | Aim a crosshair (or tap) at two points to measure between them. Each point is the median of ~12 frames of high-confidence LiDAR depth (snapped to a wall plane when they agree). Type in your tape value to log the error, and share the report |
| **Honesty** | Confidence badges on every value, a tracking quality pill, the anchor drift ARKit corrected, measurements paused when tracking is limited, Recalibrate |
| **Room scanning** | RoomPlan captures walls, floor, doors, windows and furniture. Saved with an ARKit world map, a USDZ export and the raw RoomPlan JSON |
| **Find a case online** | Search for a case that isn't in the catalogue: the app opens a web search, reads sizes off the page, and adds the one you confirm. It is a plain box marked "may not be accurate" everywhere. Your search goes to DuckDuckGo and the sites you open |
| **Saved spaces** | Place cases in a saved room in 3D without re-scanning; reopen it in AR (relocalises and restores placements); multiple layouts; ranked comparison of placements |
| **Products** | 3D turntable preview, a to-scale front and side drawing, specs, dimension sources and notes. Products are JSON files, not code |

## Architecture

```
App/                       iOS app target (SwiftUI + ARKit + RealityKit + RoomPlan)
  AR/                      ARPlacementController (session, gestures, evaluation), mesh extraction
  Scan/                    RoomScanController (RoomPlan on an app-owned ARSession)
  Rendering/               Product model builder, measurement guides, wood texture, room renderer
  Stores/                  Catalog (JSON), saved spaces (files), settings
  Views/                   Home, AR screen, scan, spaces, compare, products, settings
  Support/SIMDBridging     the ONLY metres ↔ millimetres conversion point
Packages/SpaceCore/        Platform-independent Swift package: geometry, ClearanceEngine,
                           FitEvaluator, ProductSpec/validator, RoomModel, SavedSpace (+ tests)
Catalog/Products/*.json    Product specs and 3D part layout, bundled as data
project.yml                XcodeGen spec (the .xcodeproj is generated in CI)
.github/workflows/         CI: Linux core tests, macOS build, IPA packaging
docs/PLAN.md               Research, design decisions, measurement method, limitations
```

- **Millimetres everywhere** inside SpaceCore (`Double`). ARKit and RealityKit
  metres are converted only in `SIMDBridging.swift`.
- **SpaceCore has no Apple-only dependencies**, so all measurement logic is
  unit-tested on Linux and macOS (54 tests, including noisy-LiDAR simulations and the official dimensions
  of the XR WOOD).
- **Products are data.** Add a case by adding `Catalog/Products/<id>.json`.
  `ProductValidator` rejects any model whose parts do not exactly span the
  published dimensions. A USDZ can be referenced with `usdzAsset`; it is used
  only if its bounds match the official size within 1% and is never rescaled.
- How ARKit, RealityKit and RoomPlan are combined, and how clearances and
  confidence are computed: see [`docs/PLAN.md`](docs/PLAN.md).

### Adding another product

1. Copy `Catalog/Products/montech-xr-wood-white.json` and give it a new `id`.
2. Set `dimensions` from the manufacturer's spec sheet, in mm.
3. Describe the parts (boxes in mm; origin at the footprint centre; +X right,
   +Y up, +Z front) and materials (`painted`, `wood`, `glass`, `mesh`,
   `light`).
4. Push. CI fails if the parts do not exactly fill the official envelope.

`category` can be `pcCase`, `monitor`, `desk`, `peripheral` or `other`, so
desks, monitors and the rest of a setup use the same pipeline.

## Building (GitHub Actions, no Mac needed)

Push to GitHub. The **iOS build** workflow (`.github/workflows/ios-build.yml`)
runs these jobs:

1. **SpaceCore tests (Linux):** `swift test` in the `swift:6.1` container.
2. **Build iOS app (macOS):** on `macos-26-intel` with the latest stable Xcode, it
   installs XcodeGen, runs the SpaceCore tests again, generates the project,
   builds for `generic/platform=iOS` **without code signing**, and packages
   `PCSpace-unsigned.ipa`.
3. **Optional signed IPA:** runs only if signing secrets are configured (paid
   account, see below).

Download the IPA from the workflow run page under **Artifacts →
PCSpace-unsigned-ipa** (it is a zip that contains the `.ipa`). If the build
fails, the `xcodebuild-log` artifact has the full compiler output.

Private repositories get a monthly allowance of free GitHub Actions minutes.
macOS minutes count 10× against it, and a build takes roughly 5–10 minutes.

## Installing on your iPhone

### Option A: free Apple ID (no paid developer account)

The unsigned IPA must be **re-signed with your Apple ID** by a sideloading
tool on your Windows PC:

- **[Sideloadly](https://sideloadly.io)** (Windows): install the
  **non-Microsoft-Store** versions of iTunes and iCloud, connect the iPhone by
  USB, trust the computer, drag `PCSpace-unsigned.ipa` in, and sign in with
  your Apple ID.
- **AltStore / SideStore:** AltServer for Windows installs AltStore, which can
  then install and refresh IPAs. SideStore can refresh on-device after a
  one-time setup.

Then, on the iPhone:

1. **Settings → Privacy & Security → Developer Mode → On** (the phone restarts).
2. **Settings → General → VPN & Device Management →** trust your Apple ID's
   developer profile.

**Free account limits:**

- Apps expire after **7 days**. Re-sign or refresh them; AltStore and SideStore
  can do this automatically.
- At most **3 sideloaded apps** active at once, and **10 App IDs per 7 days**.
- Some entitlements are unavailable. This app needs none beyond the camera, so
  ARKit, LiDAR and RoomPlan all work.
- Your data (saved scans) survives a re-sign if the bundle ID stays the same.
  Keep using the same tool and Apple ID.

### Option B: paid Apple Developer Program ($99/year)

Create an Apple Development certificate (.p12) and a development provisioning
profile that includes your iPhone's UDID. Then add these repository secrets:

| Secret | Value |
|---|---|
| `BUILD_CERTIFICATE_BASE64` | base64 of the .p12 |
| `P12_PASSWORD` | the .p12 password |
| `PROVISIONING_PROFILE_BASE64` | base64 of the .mobileprovision |
| `KEYCHAIN_PASSWORD` | any random string |
| `TEAM_ID` | your 10-character team ID |
| `EXPORT_METHOD` (optional) | `development` (default) or `ad-hoc` |

CI then also produces `PCSpace-signed.ipa`, which installs directly (for
example with Apple Configurator, or Sideloadly without re-signing) and lasts
for the profile's validity. Without a Mac, the certificate's CSR can be made
with OpenSSL on Windows.

## Using the app

1. **Start AR placement.** Move the phone slowly until the footprint outline
   appears on the floor or desk. The label says which surface was detected.
2. **Place here.** The case appears at full size, facing you.
   - **Move:** drag the case. It stays on the surface it stands on while you
     drag; let go past a desk edge and it settles onto the floor below.
   - **Rotate:** drag anywhere off the case (circling the orange ring), or
     twist with two fingers. The case never moves while it turns.
   - **Snapping** (on by default, in the ⚙︎ menu): near a wall the case squares up
     with it, and a side within 4 cm of touching the wall, or of its wanted
     gap, snaps to that position. A haptic tick and a green label tell you.
   - **Fine adjust** (d-pad button): move 1, 5, 10 or 50 mm towards the case's
     own front, rear or sides, or turn by 1°. Hold an arrow to repeat.
   - **Align rear to wall** turns the case's back to the nearest detected wall
     and moves it to your wanted rear gap.
3. The panel shows the fit verdict. Swipe it up (or tap it) for each clearance
   with its badge, and swipe it down to shrink it. Green
   lines are measured and amber lines are estimated.
4. Walk around it. Real objects hide the case (occlusion), which is a good way
   to check it against your desk.
5. **Save** stores the layout and the AR map. In **Saved spaces** you can
   reopen it in AR, view it in 3D, add layouts and **Compare** them.
6. For best results, **Scan a room** first. RoomPlan captures the walls and
   furniture so they can be used without re-scanning.

### Validation checklist (do this once with a tape measure)

- Place the case 100 mm from a wall (measured with tape). The rear clearance
  should read 100 ± 20 mm, **Measured**.
- Place it under a desk. "Space above" should match the tape distance from the
  case's top to the desk underside.
- Slide it past a desk edge. It should report **Overhangs**.
- Shake the phone hard. Tracking should show **Moving too fast** and
  measurements should pause.

## Limitations

See [`docs/PLAN.md` §4](docs/PLAN.md#4-known-limitations). In short: LiDAR has
roughly ±1–2 cm error and about 2.5 m of reliable range. It cannot see hidden
or transparent obstructions. RoomPlan models furniture as boxes, so
saved-room values are estimates. Tracking drift is corrected by ARKit anchors
but not eliminated.

## Development without a Mac

- `Packages/SpaceCore` builds and tests anywhere Swift runs, including Windows
  (Swift for Windows) or WSL/Docker on Linux: `swift test --package-path
  Packages/SpaceCore`.
- The iOS target compiles only on macOS, so CI is the compiler. Push, then read
  the `xcodebuild-log` artifact if it fails.
- On a Mac: `brew install xcodegen && xcodegen generate && open
  ARPCSpace.xcodeproj`.

## Sources for product data

The full list is in the product JSON. Dimensions are from Montech's
[XR Wood product page](https://www.montechpc.com/xr-wood). TechPowerUp, KitGuru
and Scan UK list a 461 mm depth instead; the app uses the official 475 mm.
