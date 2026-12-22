import ARKit
import Foundation
import RoomPlan
import SpaceCore

/// Runs a RoomPlan capture on an ARSession that we own, so that the ARKit
/// world map can be saved with the scan. Saved placements, the RoomPlan model
/// and the world map then all share one coordinate system, which lets a saved
/// space be relocalised in AR later.
@MainActor
final class RoomScanController: ObservableObject {
    enum State: Equatable {
        case ready, scanning, processing, finished, saving, saved(UUID), failed(String)
    }

    @Published private(set) var state: State = .ready
    @Published private(set) var room: CapturedRoom?
    @Published private(set) var worldMapCaptured = false

    let arSession = ARSession()
    private(set) lazy var captureView: RoomCaptureView = {
        let view = RoomCaptureView(frame: .zero, arSession: arSession)
        view.delegate = delegateProxy
        return view
    }()
    private lazy var delegateProxy = RoomCaptureDelegateProxy { [weak self] room, error in
        Task { @MainActor in self?.didFinishProcessing(room: room, error: error) }
    }
    private var worldMap: ARWorldMap?

    var isSupported: Bool { RoomCaptureSession.isSupported }

    func start() {
        guard isSupported else {
            state = .failed("Room scanning needs a LiDAR-equipped iPhone or iPad.")
            return
        }
        guard state == .ready else { return }
        var configuration = RoomCaptureSession.Configuration()
        configuration.isCoachingEnabled = true
        captureView.captureSession.run(configuration: configuration)
        state = .scanning
    }

    /// Stops capturing (keeping the AR session alive), grabs the world map and
    /// lets RoomPlan process the final model.
    func finish() {
        guard state == .scanning else { return }
        state = .processing
        captureView.captureSession.stop(pauseARSession: false)
        arSession.getCurrentWorldMap { [weak self] map, _ in
            Task { @MainActor in
                self?.worldMap = map
                self?.worldMapCaptured = map != nil
            }
        }
    }

    func cancel() {
        if state == .scanning { captureView.captureSession.stop() }
        arSession.pause()
    }

    private func didFinishProcessing(room: CapturedRoom?, error: Error?) {
        if let room {
            self.room = room
            state = .finished
        } else {
            state = .failed(error?.localizedDescription ?? "RoomPlan could not process this scan. Try again with slower, wider sweeps.")
        }
    }

    var summary: String {
        guard let room else { return "" }
        var parts = ["\(room.walls.count) walls"]
        if !room.doors.isEmpty { parts.append("\(room.doors.count) doors") }
        if !room.windows.isEmpty { parts.append("\(room.windows.count) windows") }
        parts.append("\(room.objects.count) objects")
        return parts.joined(separator: " · ")
    }

    /// Persists the scan as a new saved space.
    func save(name: String, into store: SpaceStore) {
        guard let room else { return }
        state = .saving
        var space = SavedSpace(name: name.isEmpty ? "Scanned room" : name)
        let directory = store.directory(for: space.id)
        do {
            let model = RoomModel(capturedRoom: room)
            try store.saveRoomModel(model, for: space.id)
            space.hasRoomModel = true
            // Archival copy of RoomPlan's own representation.
            let raw = try JSONEncoder().encode(room)
            try raw.write(to: directory.appendingPathComponent(SpaceStore.FileName.capturedRoom), options: .atomic)
            // USDZ for viewing in Files / Quick Look.
            do {
                try room.export(to: directory.appendingPathComponent(SpaceStore.FileName.usdz))
                space.hasUSDZ = true
            } catch {
                print("USDZ export failed: \(error)")
            }
            if let map = worldMap {
                try store.saveWorldMap(map, for: space.id)
                space.hasWorldMap = true
            }
            space.summary = summary
            space.layouts = [PlacementLayout(name: "Option A")]
            store.save(space)
            if let message = store.lastError { state = .failed(message); return }
            arSession.pause()
            state = .saved(space.id)
        } catch {
            state = .failed("Could not save the scan: \(error.localizedDescription)")
        }
    }
}

/// RoomPlan's delegate protocols inherit NSCoding; keeping them on a small
/// non-isolated proxy avoids actor-isolation issues in the controller.
final class RoomCaptureDelegateProxy: NSObject, RoomCaptureViewDelegate {
    private let onPresent: (CapturedRoom?, Error?) -> Void

    init(onPresent: @escaping (CapturedRoom?, Error?) -> Void) {
        self.onPresent = onPresent
        super.init()
    }

    required init?(coder: NSCoder) { nil }
    func encode(with coder: NSCoder) {}

    func captureView(shouldPresent roomDataForProcessing: CapturedRoomData, error: Error?) -> Bool {
        true
    }

    func captureView(didPresent processedResult: CapturedRoom, error: Error?) {
        onPresent(processedResult, error)
    }
}

extension RoomModel {
    /// Converts RoomPlan output (metres) into the millimetre RoomModel.
    init(capturedRoom room: CapturedRoom) {
        func confidence(_ c: CapturedRoom.Confidence) -> RoomConfidence {
            switch c {
            case .high: return .high
            case .medium: return .medium
            case .low: return .low
            @unknown default: return .low
            }
        }
        func dims(_ d: simd_float3) -> Vec3 { Vec3(metres: d) }

        var elements: [Element] = []
        func add(_ surfaces: [CapturedRoom.Surface], kind: ElementKind) {
            for s in surfaces {
                let polygon = s.polygonCorners.isEmpty ? nil : s.polygonCorners.map { Vec3(metres: $0) }
                elements.append(Element(id: s.identifier, kind: kind, category: kind.rawValue,
                                        transform: RigidTransform(s.transform), dimensions: dims(s.dimensions),
                                        polygon: polygon, confidence: confidence(s.confidence)))
            }
        }
        add(room.walls, kind: .wall)
        add(room.doors, kind: .door)
        add(room.windows, kind: .window)
        add(room.openings, kind: .opening)
        add(room.floors, kind: .floor)
        for o in room.objects {
            elements.append(Element(id: o.identifier, kind: .object, category: String(describing: o.category),
                                    transform: RigidTransform(o.transform), dimensions: dims(o.dimensions),
                                    confidence: confidence(o.confidence)))
        }
        self.init(elements: elements, capturedAt: Date())
    }
}
