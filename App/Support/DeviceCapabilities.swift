import ARKit
import RoomPlan

/// What the current device can do. The app is designed for LiDAR iPhones
/// (Pro models); on other devices AR placement still works with camera-only
/// plane detection, but clearance measurements are disabled and RoomPlan is
/// unavailable.
enum DeviceCapabilities {
    /// World tracking is available (any ARKit device).
    static var supportsWorldTracking: Bool { ARWorldTrackingConfiguration.isSupported }

    /// Scene reconstruction requires the LiDAR scanner.
    static var hasLiDAR: Bool { ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) }

    static var supportsMeshClassification: Bool {
        ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification)
    }

    /// Per-pixel LiDAR depth.
    static var supportsSceneDepth: Bool {
        ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth)
    }

    /// RoomPlan requires LiDAR.
    static var supportsRoomPlan: Bool { RoomCaptureSession.isSupported }

    static var summary: String {
        if hasLiDAR { return "LiDAR scanner available" }
        if supportsWorldTracking { return "No LiDAR: camera-only AR, measurements disabled" }
        return "AR not supported on this device"
    }
}
