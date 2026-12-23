# Research, architecture decisions and development plan

## 1. Framework research (December 2026)

| Framework | Used for | Availability | Notes |
|---|---|---|---|
| ARKit world tracking | 6-DoF tracking, anchors, plane detection, raycasts | iOS 11+ | `ARWorldTrackingConfiguration` |
| ARKit scene reconstruction | LiDAR mesh (`ARMeshAnchor`) with per-face classification | iOS 13.4+, **LiDAR devices only** | `.meshWithClassification`: wall, floor, ceiling, table, seat, door, window |
| ARKit world maps | Save and relocalise a session | iOS 12+ | `ARWorldMap` (NSSecureCoding) |
| RealityKit | Rendering, occlusion by the LiDAR mesh, entity anchoring | iOS 13+ | `ARView` (supports iOS 17). `RealityView` needs iOS 18 for AR on iPhone, so it is not used |
| RoomPlan | Parametric room capture (walls, doors, windows, floors, furniture boxes) | iOS 16+, **LiDAR only** | iOS 17 adds `Codable` `CapturedRoom`, `floors`, `polygonCorners`, and a custom `ARSession` (`RoomCaptureView(frame:arSession:)`) |
| Reality Composer Pro | Authoring USD scenes | macOS only | Not usable without a Mac. The product model is generated in code from JSON instead, and a USDZ can be dropped in later (validated against official dimensions) |

**Deployment target: iOS 17.0.** This is the lowest version that has every
RoomPlan feature the app needs (custom ARSession for world-map saving,
`Codable` rooms, floors). The iPhone 18 Pro Max runs a much newer iOS, so this
costs nothing.

**Hardware:** Apple lists a LiDAR Scanner on the iPhone 18 Pro / Pro Max spec
page. The app still checks capabilities at runtime (`DeviceCapabilities`) and
degrades on non-LiDAR devices: placement works, measurements are disabled, and
room scanning is unavailable.

## 2. Product dimensions (Montech XR WOOD)

| Source | L (depth) × W × H |
|---|---|
| **Montech official product page** | **475 × 230 × 456 mm** (carton 555 × 290 × 515) |
| PCPartPicker, Tom's Hardware, Pangoly, PC Unboxing | 475 × 230 × 456 mm |
| TechPowerUp, KitGuru, Scan UK | 461 × 230 × 456 mm |

The app uses the manufacturer's **475 mm** depth. It is the official figure and
the more conservative one for fit checks. The discrepancy is shown in the app.
Visual panel layout (wood strip width, fan positions, feet) is approximated from
product imagery and labelled as such. The outer envelope is enforced by unit
tests (`CatalogTests.testMontechXRWoodOfficialDimensions` and
`ProductValidator`).

## 3. Architecture

```
┌──────────────────────── iOS app (App/) ────────────────────────┐
│ SwiftUI views (Home, AR, Scan, Spaces, Products, Settings)     │
│ ARPlacementController: ARView + ARSession (LiDAR mesh, planes) │
│ RoomScanController:    RoomCaptureView on our own ARSession    │
│ VirtualRoomController: non-AR 3D view of a saved RoomModel     │
│ Rendering: ProductEntityFactory, MeasurementGuides, WoodTexture│
│ Stores: CatalogStore (JSON), SpaceStore (files), SettingsStore │
│ SIMDBridging: the only metres ↔ millimetres conversion point  │
└───────────────┬─────────────────────────────────────────────────┘
                │ value types only (mm, Double)
┌───────────────▼──────── SpaceCore (Swift package) ──────────────┐
│ Vec3/Pose/OrientedBox/Triangle/AABB geometry                    │
│ ObstacleMesh + ObstacleRaycaster (with source + classification) │
│ ClearanceEngine → ClearanceReport (per face + confidence)       │
│ FitEvaluator → FitAssessment (verdict, reasons, caveats)        │
│ ProductSpec + ProductValidator + loader, RoomModel, SavedSpace  │
└─────────────────────────────────────────────────────────────────┘
Catalog/Products/*.json: product data and 3D part layout (no code)
```

### How ARKit, RealityKit and RoomPlan work together

1. **Room scan (RoomPlan):** `RoomCaptureView` runs on an `ARSession` owned by
   the app. When scanning stops (`stop(pauseARSession: false)`), the app saves
   the ARKit `ARWorldMap` from that same session. RoomPlan geometry, the world
   map and any later placements therefore share one coordinate system.
2. **Saved space, no re-scan:** the RoomPlan result is converted to a
   millimetre `RoomModel` and rendered in a non-AR 3D view. Products are placed
   with taps on the room's floor and furniture tops. Clearances are computed
   against the RoomPlan geometry and are always labelled **estimated**, because
   RoomPlan simplifies furniture to boxes.
3. **Saved space, in AR:** the AR session starts with `initialWorldMap`. Once
   ARKit relocalises, saved placements reappear in place, and clearances use
   both the live LiDAR mesh (measured) and the saved RoomPlan geometry
   (estimated).
4. **Live AR placement:** `ARWorldTrackingConfiguration` with
   `.meshWithClassification` and horizontal and vertical plane detection.
   Placement raycasts against detected planes, with estimated planes as a
   fallback. Each product has an `ARAnchor`, and the app applies its corrections to the
   product as the map is refined. After every move the anchor is recreated.

### Measurement method

Every 0.25 s, for the selected product:

- **Clearance per face:** a 5 × 5 grid of rays is cast outward from the left,
  right, front, rear and top faces. The rays are tested against the LiDAR
  mesh, the vertical wall planes ARKit fits from LiDAR, RoomPlan elements and
  other placed products. To make this accurate on real, noisy LiDAR data:
  - Rays on vertical faces start **60 mm above the base**. Lower rays skim the
    bumpy floor mesh and the rounded floor/wall junction.
  - **Grazing hits are ignored**: a surface met at more than about 70° from
    its normal, such as floor bumps under a horizontal ray, is not an
    obstruction.
  - Where an ARKit **wall plane** agrees with the mesh (within 50 mm), the
    flatter plane is used. A nearer mesh hit, meaning something in front of
    the wall, still wins.
  - The nearest surface's hits are **least-squares plane-fitted** in face
    coordinates. The clearance is the fitted surface's closest point over the
    face, so noise is averaged out while angled walls are still measured at
    their closest corner. If the fit is poor (RMS above 12 mm, meaning
    clutter), the nearest single hit is used instead. The fit residual is
    shown as ±.
  - On synthetic meshes with ±10–20 mm noise, this reads within 0.2 mm of
    the true gap, where the old "closest hit" method read 7–13 mm short
    (`NoisyMeshTests`).
- **Nearest wall and nearest object:** taken from the horizontal rays, split by
  classification.
- **Support:** five downward rays (four corners and the centre) detect
  overhanging desk edges and floating or sunk placement.
- **Collision:** a separating-axis triangle/box test against the product box,
  shrunk by tolerances so the supporting surface and LiDAR noise are ignored.
  At least 4 LiDAR triangles are needed before a collision is reported.

**Confidence rules (shown next to every value):**

- **Measured:** live LiDAR mesh, distance ≤ 2.5 m, at least a third of the
  face's rays agree, and tracking is normal.
- **Estimated:** RoomPlan geometry, long range, sparse hits, or degraded
  tracking.
- **Not detected:** nothing within 3 m. The area may simply be unscanned, so
  this is never presented as "clear".
- **Unavailable:** tracking was lost. The fit verdict becomes "Not enough data".

## 4. Known limitations

- LiDAR cannot see through walls, behind furniture, under fabric, or reliably
  detect thin cables, glass or mirrors. Typical mesh error is around ±1–2 cm.
  Values are rounded to 5 mm to avoid implying more precision than that.
- Mesh quality drops beyond about 2.5–3 m and in dark or featureless rooms.
- ARKit tracking can drift on large walks. The app shows the anchor correction
  ARKit applied, flags limited tracking, and offers Recalibrate.
- RoomPlan approximates furniture as boxes, and very cluttered or open-plan
  spaces may be segmented imperfectly.
- Relocalisation needs the same lighting and layout as when the space was
  scanned.
- The visual model is parametric (box parts). It is not a photographic replica.

## 5. Delivery constraints (Windows, no Mac, no paid account)

See the README's *Installing on your iPhone* section for the signing options
and their limits.

## 6. Development stages

1. SpaceCore: geometry, clearance engine, fit rules, catalogue, persistence,
   with 54 unit tests (run on Linux and macOS in CI). **Done.**
2. Product JSON with official dimensions and validator. **Done.**
3. AR placement: LiDAR session, reticle footprint, anchoring, drag/rotate,
   no scaling, reset/remove, tracking feedback, recalibrate. **Done.**
4. Measurement overlays and clearance panel. **Done.**
5. RoomPlan scanning with world-map saving, saved spaces, 3D room view,
   relocalised AR, layouts and comparison. **Done.**
6. CI: Linux core tests, macOS build, unsigned IPA, optional signed IPA.
   **Done.** Compile verification happens in CI (see README).
7. On-device validation with a tape measure (see README checklist). **Needs
   your iPhone.**
