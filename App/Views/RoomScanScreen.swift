import RoomPlan
import SpaceCore
import SwiftUI

struct RoomCaptureContainer: UIViewRepresentable {
    let controller: RoomScanController

    func makeUIView(context: Context) -> RoomCaptureView {
        let view = controller.captureView
        controller.start()
        return view
    }

    func updateUIView(_ uiView: RoomCaptureView, context: Context) {}
}

/// Dedicated room scanning mode (RoomPlan): walls, floor, doors, windows and
/// furniture are captured into a parametric model that is saved for later.
struct RoomScanScreen: View {
    var onSaved: (UUID) -> Void = { _ in }

    @StateObject private var controller = RoomScanController()
    @EnvironmentObject private var spaces: SpaceStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = "My room"

    var body: some View {
        ZStack {
            if controller.isSupported {
                RoomCaptureContainer(controller: controller)
                    .ignoresSafeArea()
            } else {
                unsupported
            }

            VStack {
                HStack {
                    Button {
                        controller.cancel()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.headline)
                            .frame(width: 44, height: 44)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    .accessibilityLabel("Close")
                    Spacer()
                }
                .foregroundStyle(.white)
                Spacer()
                bottomPanel
            }
            .padding(14)
        }
        .statusBarHidden()
        .animation(.smooth, value: controller.state)
    }

    @ViewBuilder
    private var bottomPanel: some View {
        switch controller.state {
        case .ready, .scanning:
            VStack(spacing: 10) {
                Text("Sweep slowly across the floor, walls, desk and furniture where the PC will go. Keep 1–3 m from surfaces.")
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                Button {
                    controller.finish()
                } label: {
                    Label("Done scanning", systemImage: "checkmark")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(controller.state != .scanning)
            }
            .padding(16)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))

        case .processing:
            HStack(spacing: 12) {
                ProgressView()
                Text("Processing room model…").font(.subheadline.weight(.medium))
            }
            .padding(16)
            .frame(maxWidth: .infinity)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))

        case .finished, .saving:
            VStack(alignment: .leading, spacing: 12) {
                Text("Scan complete").font(.headline)
                Text(controller.summary).font(.subheadline).foregroundStyle(.secondary)
                Label(controller.worldMapCaptured
                      ? "AR map captured: this space can be reopened in AR."
                      : "AR map not captured: the space can be viewed in 3D but not relocalised in AR.",
                      systemImage: controller.worldMapCaptured ? "checkmark.circle" : "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(controller.worldMapCaptured ? Theme.measured : Theme.estimated)
                Text("RoomPlan simplifies furniture to boxes, so clearances in a saved room are shown as estimates. Live AR with LiDAR gives measured values.")
                    .font(.caption2).foregroundStyle(.secondary)
                TextField("Name", text: $name)
                    .textFieldStyle(.roundedBorder)
                Button {
                    controller.save(name: name, into: spaces)
                } label: {
                    Label("Save space", systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(controller.state == .saving)
            }
            .padding(16)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))

        case .saved(let id):
            VStack(spacing: 12) {
                Label("Saved", systemImage: "checkmark.seal.fill")
                    .font(.headline)
                    .foregroundStyle(Theme.measured)
                Button {
                    dismiss()
                    onSaved(id)
                } label: {
                    Text("Open space").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
            .padding(16)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))

        case .failed(let message):
            VStack(spacing: 12) {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.subheadline)
                    .foregroundStyle(Theme.danger)
                Button("Close") {
                    controller.cancel()
                    dismiss()
                }
                .buttonStyle(.bordered)
            }
            .padding(16)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
    }

    private var unsupported: some View {
        VStack(spacing: 12) {
            Image(systemName: "sensor.tag.radiowaves.forward")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
            Text("Room scanning needs LiDAR")
                .font(.title3.weight(.semibold))
            Text("RoomPlan is only available on devices with a LiDAR scanner, such as iPhone Pro models.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background)
    }
}
