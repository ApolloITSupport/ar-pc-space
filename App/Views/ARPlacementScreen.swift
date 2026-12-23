import ARKit
import SpaceCore
import SwiftUI

/// Entry point: reads the environment stores and creates the AR session view.
struct ARPlacementScreen: View {
    let context: ARLaunchContext
    @EnvironmentObject private var catalog: CatalogStore
    @EnvironmentObject private var settings: SettingsStore

    var body: some View {
        ARPlacementSessionView(catalog: catalog, settings: settings, context: context)
    }
}

private struct ARPlacementSessionView: View {
    @StateObject private var controller: ARPlacementController
    @ObservedObject private var settings: SettingsStore
    @EnvironmentObject private var catalog: CatalogStore
    @EnvironmentObject private var spaces: SpaceStore
    @Environment(\.dismiss) private var dismiss

    @State private var panelExpanded = false
    @State private var showSave = false
    @State private var showRecalibrateConfirm = false
    @State private var showFineAdjust = false
    @State private var nudgeStep: Double = 5
    @State private var tapeText = ""
    @FocusState private var tapeFocused: Bool

    init(catalog: CatalogStore, settings: SettingsStore, context: ARLaunchContext) {
        _controller = StateObject(wrappedValue: ARPlacementController(catalog: catalog, settings: settings, context: context))
        _settings = ObservedObject(wrappedValue: settings)
    }

    var body: some View {
        ZStack {
            ARViewContainer(controller: controller)
                .ignoresSafeArea()

            if controller.isMeasuring {
                crosshair
            }

            VStack(spacing: 10) {
                topBar
                if controller.relocalization == .relocalizing {
                    banner(icon: "location.viewfinder", text: "Point at the area you scanned to restore your saved room.", color: Theme.estimated)
                } else if controller.relocalization == .failed {
                    banner(icon: "exclamationmark.triangle", text: "Could not restore the saved room. Recalibrate and place again.", color: Theme.danger)
                }
                if !controller.hasLiDAR {
                    banner(icon: "sensor.tag.radiowaves.forward", text: "No LiDAR detected: placement works, but clearance measurements are disabled.", color: Theme.estimated)
                }
                if let toast = controller.toast {
                    banner(icon: "info.circle", text: toast, color: .white)
                        .onTapGesture { controller.toast = nil }
                        .task(id: toast) {
                            try? await Task.sleep(for: .seconds(5))
                            if controller.toast == toast { controller.toast = nil }
                        }
                }
                Spacer()
                if let interaction = controller.interaction ?? (controller.snapStatus != nil ? .moving : nil),
                   !controller.isMeasuring, !controller.isPlacing {
                    gestureChip(interaction)
                }
                if controller.isMeasuring {
                    measureCard
                } else if controller.isPlacing {
                    placementCard
                } else {
                    measurementPanel
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
            .animation(.smooth(duration: 0.3), value: controller.isPlacing)
            .animation(.smooth(duration: 0.3), value: controller.isMeasuring)
            .animation(.smooth(duration: 0.3), value: controller.toast)
            .animation(.smooth(duration: 0.2), value: controller.snapStatus)
            .animation(.smooth(duration: 0.2), value: controller.interaction)
        }
        .statusBarHidden()
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showSave) {
            SaveLayoutSheet(controller: controller)
                .presentationDetents([.medium])
        }
        .confirmationDialog("Recalibrate AR?", isPresented: $showRecalibrateConfirm, titleVisibility: .visible) {
            Button("Recalibrate", role: .destructive) { controller.recalibrate() }
        } message: {
            Text("Restarts tracking from scratch and removes placed items. Use this if the case seems to drift or float.")
        }
        .onDisappear { controller.pause() }
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: 10) {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.headline)
                    .frame(width: 44, height: 44)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .accessibilityLabel("Close")

            trackingPill
            Spacer()

            Menu {
                Toggle("Occlusion by real objects", isOn: $settings.occlusionEnabled)
                Toggle("Show LiDAR mesh", isOn: $settings.showMesh)
                Toggle("Dimension guides", isOn: $settings.showDimensionGuides)
                Toggle("Clearance guides", isOn: $settings.showClearanceGuides)
                Toggle("Snap to walls", isOn: $settings.snappingEnabled)
                Toggle("Assume items are cleared", isOn: $settings.assumeCleared)
                Divider()
                Button { controller.isMeasuring = true } label: {
                    Label("Measure distance", systemImage: "ruler")
                }
                Divider()
                Button(role: .destructive) { showRecalibrateConfirm = true } label: {
                    Label("Recalibrate AR", systemImage: "arrow.triangle.2.circlepath")
                }
                Button(role: .destructive) { controller.removeAll() } label: {
                    Label("Remove all items", systemImage: "trash")
                }
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.headline)
                    .frame(width: 44, height: 44)
                    .background(.ultraThinMaterial, in: Circle())
            }
        }
        .foregroundStyle(.white)
    }

    private var trackingPill: some View {
        let t = controller.tracking
        let color: Color = t.level == .good ? Theme.measured : (t.level == .limited ? Theme.estimated : Theme.danger)
        return HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 0) {
                Text(t.title).font(.caption.weight(.semibold))
                Text(t.detail ?? "\(controller.mapping.displayName) · \(controller.meshTriangleCount.formatted()) mesh triangles")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.ultraThinMaterial, in: Capsule())
        .animation(.smooth, value: t)
    }

    private func banner(icon: String, text: String, color: Color) -> some View {
        Label(text, systemImage: icon)
            .font(.footnote.weight(.medium))
            .foregroundStyle(color)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .transition(.move(edge: .top).combined(with: .opacity))
    }

    // MARK: Gesture feedback

    private func gestureChip(_ interaction: ARPlacementController.Interaction) -> some View {
        let snapped = controller.snapStatus != nil
        return HStack(spacing: 8) {
            Image(systemName: snapped ? "rectangle.portrait.and.arrow.forward"
                  : (interaction == .rotating ? "arrow.triangle.2.circlepath" : "arrow.up.and.down.and.arrow.left.and.right"))
            Text(controller.snapStatus ?? (interaction == .rotating ? "Rotating" : "Moving"))
                .monospacedDigit()
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(snapped ? Theme.measured : .white)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: Capsule())
        .transition(.scale.combined(with: .opacity))
    }

    private var crosshair: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.9), lineWidth: 1.5).frame(width: 28, height: 28)
            Circle().fill(Theme.accent).frame(width: 5, height: 5)
        }
        .shadow(color: .black.opacity(0.6), radius: 2)
        .allowsHitTesting(false)
        .ignoresSafeArea()
    }

    // MARK: Measure card

    private var measureCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Measure", systemImage: "ruler").font(.headline)
                Spacer()
                Button("Done") { controller.isMeasuring = false }
                    .buttonStyle(.borderedProminent)
            }
            if let mm = controller.measuredDistanceMM ?? controller.liveMeasureMM {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(LengthFormat.mm(mm))
                        .font(.system(size: 40, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(controller.measuredDistanceMM == nil ? .secondary : .primary)
                    Text(LengthFormat.cm(mm)).font(.title3).foregroundStyle(.secondary)
                }
            }
            Text(controller.measuredDistanceMM != nil ? "Add a point to start a new measurement."
                 : (controller.measurePointCount == 0 ? "Aim the circle at the first point" : "Aim the circle at the second point"))
                .font(.subheadline.weight(.semibold))
            Button {
                controller.addMeasurePointAtCrosshair()
            } label: {
                Label(controller.isCapturingPoint ? "Hold still…" : "Add point",
                      systemImage: controller.isCapturingPoint ? "hourglass" : "plus.circle.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(controller.isCapturingPoint)

            if controller.measuredDistanceMM != nil {
                HStack(spacing: 8) {
                    TextField("Your tape measure says (mm)", text: $tapeText)
                        .keyboardType(.decimalPad)
                        .focused($tapeFocused)
                        .textFieldStyle(.roundedBorder)
                    Button("Log") {
                        if let v = Double(tapeText.replacingOccurrences(of: ",", with: ".")), v > 0 {
                            controller.logTapeMeasurement(v)
                            tapeText = ""
                            tapeFocused = false
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(Double(tapeText.replacingOccurrences(of: ",", with: ".")) == nil)
                }
            }

            if !controller.accuracyLog.isEmpty {
                accuracyLogView
            }

            Text("Each point averages about 12 frames of LiDAR depth, so hold still for a moment. Best from 0.5–1.5 m away, aimed straight at the surface. Type in your tape value to log the error; send me the report.")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private var accuracyLogView: some View {
        let log = controller.accuracyLog
        let meanAbs = log.map { abs($0.errorMM) }.reduce(0, +) / Double(log.count)
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(log.enumerated()), id: \.element.id) { i, e in
                HStack {
                    Text("\(i + 1).").foregroundStyle(.secondary)
                    Text("app \(LengthFormat.mm(e.appMM)) · tape \(LengthFormat.mm(e.tapeMM))")
                    Spacer()
                    Text(String(format: "%+.0f mm", e.errorMM))
                        .foregroundStyle(abs(e.errorMM) <= 10 ? Theme.measured : (abs(e.errorMM) <= 25 ? Theme.estimated : Theme.danger))
                }
                .font(.caption.monospacedDigit())
            }
            HStack {
                Text(String(format: "Average error %.0f mm", meanAbs)).font(.caption.weight(.semibold))
                Spacer()
                Button("Clear") { controller.clearAccuracyLog() }.font(.caption)
                ShareLink(item: controller.accuracyReport) {
                    Label("Share", systemImage: "square.and.arrow.up").font(.caption.weight(.semibold))
                }
            }
        }
        .padding(10)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: Placement card

    private var placementCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(controller.pendingProduct?.displayName ?? "Choose a product")
                        .font(.headline)
                    if let d = controller.pendingProduct?.dimensions {
                        Text("\(LengthFormat.dimensions(d))  (W × H × D)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if controller.pendingProduct?.dimensionsUnverified == true { UnverifiedSizeLabel() }
                }
                Spacer()
                Menu {
                    ForEach(catalog.products) { p in
                        Button(p.displayName) { controller.startAdding(p) }
                    }
                } label: {
                    Image(systemName: "shippingbox")
                        .font(.title3)
                        .frame(width: 44, height: 44)
                        .background(Theme.card, in: Circle())
                }
                .accessibilityLabel("Choose product")
            }

            HStack(spacing: 8) {
                Image(systemName: controller.reticleFound ? "checkmark.circle.fill" : "viewfinder")
                    .foregroundStyle(controller.reticleFound ? Theme.measured : Theme.estimated)
                Text(controller.reticleFound
                     ? "\(controller.reticleSurface ?? "Surface") detected: the outline shows the exact footprint"
                     : "Move the phone slowly over the floor or desk, aiming at a clear patch")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            HStack {
                if !controller.items.isEmpty {
                    Button("Cancel") { controller.isPlacing = false }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                }
                Button {
                    controller.placePending()
                } label: {
                    Label("Place here", systemImage: "plus.viewfinder")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!controller.reticleFound)
            }
        }
        .padding(16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    // MARK: Measurement panel

    private var selectedProduct: ProductSpec? {
        guard let id = controller.selectedID, let info = controller.items.first(where: { $0.id == id }) else { return nil }
        return catalog.product(id: info.productID)
    }

    private var measurementPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            panelHeader

            if panelExpanded {
                ScrollView {
                    panelDetails
                }
                .frame(maxHeight: 280)
            }

            if showFineAdjust { fineAdjustPad }

            controls
        }
        .padding(16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    /// Always visible: tap it, or swipe up or down, to open or shrink the panel.
    private var panelHeader: some View {
        VStack(spacing: 8) {
            Capsule()
                .fill(.secondary)
                .frame(width: 40, height: 5)
            HStack(spacing: 10) {
                if let assessment = controller.assessment {
                    VerdictCard(assessment: assessment)
                } else {
                    Text(!controller.canMeasure ? (selectedProduct?.shortName ?? "")
                         : (controller.tracking.isReliable ? "Measuring…" : "Waiting for good tracking…"))
                        .font(.footnote).foregroundStyle(.secondary)
                    Spacer()
                }
                Image(systemName: panelExpanded ? "chevron.down" : "chevron.up")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            if selectedProduct?.dimensionsUnverified == true { UnverifiedSizeLabel() }
        }
        .contentShape(Rectangle())
        .onTapGesture { setPanel(expanded: !panelExpanded) }
        .gesture(DragGesture(minimumDistance: 12).onEnded { setPanel(expanded: $0.translation.height < 0) })
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(panelExpanded ? "Hides the details" : "Shows the details")
        .accessibilityAction { setPanel(expanded: !panelExpanded) }
    }

    private func setPanel(expanded: Bool) {
        withAnimation(.smooth(duration: 0.25)) { panelExpanded = expanded }
    }

    private var panelDetails: some View {
        VStack(alignment: .leading, spacing: 10) {
            if controller.items.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(Array(controller.items.enumerated()), id: \.element.id) { index, item in
                            Button("\(index + 1). \(item.name)") { controller.selectedID = item.id }
                                .buttonStyle(.bordered)
                                .tint(item.id == controller.selectedID ? Theme.accent : .gray)
                        }
                    }
                }
            }
            if let product = selectedProduct {
                Text("\(product.displayName) · \(LengthFormat.dimensions(product.dimensions))")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let assessment = controller.assessment { VerdictDetails(assessment: assessment) }
            if let report = controller.report {
                ClearanceList(report: report, requirements: settings.requirements)
            }
            if controller.driftMM > 10 {
                Label("Tracking corrected this placement by \(LengthFormat.mm(controller.driftMM, step: 5)) since it was placed.",
                      systemImage: "scope")
                    .font(.caption)
                    .foregroundStyle(Theme.estimated)
            }
            Text("Drag the case to move it. Drag anywhere off the case (around the ring) to turn it, or twist with two fingers.")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text("Measured = live LiDAR geometry within 2.5 m with good tracking. Each value is a plane fitted through 25 rays per side, which averages out sensor noise (shown as ±). Objects the sensor cannot see (behind furniture, inside walls) are not detected.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Button { withAnimation(.smooth) { showFineAdjust.toggle() } } label: {
                Image(systemName: "dpad")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(showFineAdjust ? Theme.accent.opacity(0.35) : Theme.card,
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .accessibilityLabel(showFineAdjust ? "Hide fine adjustment" : "Fine adjustment")
            controlButton("arrow.clockwise", "Rotate 90°") { controller.rotateSelected(byDegrees: -90) }
            controlButton("rectangle.portrait.and.arrow.right", "Align rear to wall") { controller.alignSelectedToWall() }
            controlButton("arrow.uturn.backward", "Reset placement") { controller.resetPlacement() }
            controlButton("trash", "Remove") { controller.removeSelected() }
            Menu {
                ForEach(catalog.products) { p in
                    Button("Add \(p.displayName)") { controller.startAdding(p) }
                }
            } label: {
                Image(systemName: "plus")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .accessibilityLabel("Add another product")
            Button { showSave = true } label: {
                Image(systemName: "square.and.arrow.down")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(Theme.accent.opacity(0.25), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .accessibilityLabel("Save placement")
        }
        .foregroundStyle(.white)
    }

    // MARK: Fine adjustment

    private var fineAdjustPad: some View {
        VStack(spacing: 10) {
            Picker("Step", selection: $nudgeStep) {
                ForEach([1.0, 5, 10, 50], id: \.self) { Text("\(Int($0)) mm").tag($0) }
            }
            .pickerStyle(.segmented)

            HStack(alignment: .center, spacing: 14) {
                // Directions are the case's own sides, so a 5 mm step changes
                // the matching clearance by exactly 5 mm.
                Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                    GridRow {
                        Color.clear.frame(width: 1, height: 1)
                        nudgeButton("arrow.up", "Move towards the front") { controller.nudgeSelected(rightMM: 0, frontMM: nudgeStep) }
                        Color.clear.frame(width: 1, height: 1)
                    }
                    GridRow {
                        nudgeButton("arrow.left", "Move towards the left side") { controller.nudgeSelected(rightMM: -nudgeStep, frontMM: 0) }
                        Image(systemName: "pc").foregroundStyle(.secondary).frame(width: 52, height: 40)
                        nudgeButton("arrow.right", "Move towards the right side") { controller.nudgeSelected(rightMM: nudgeStep, frontMM: 0) }
                    }
                    GridRow {
                        Color.clear.frame(width: 1, height: 1)
                        nudgeButton("arrow.down", "Move towards the rear") { controller.nudgeSelected(rightMM: 0, frontMM: -nudgeStep) }
                        Color.clear.frame(width: 1, height: 1)
                    }
                }
                VStack(spacing: 6) {
                    nudgeButton("rotate.left", "Turn 1° left") { controller.rotateSelected(byDegrees: 1) }
                    nudgeButton("rotate.right", "Turn 1° right") { controller.rotateSelected(byDegrees: -1) }
                    nudgeButton("rectangle.portrait.and.arrow.right", "Square up and align rear to wall") { controller.alignSelectedToWall() }
                }
            }
            Text("Arrows move the case towards its own front, rear and sides.")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .foregroundStyle(.white)
    }

    private func nudgeButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .frame(width: 52, height: 40)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonRepeatBehavior(.enabled)
        .accessibilityLabel(label)
    }

    private func controlButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .accessibilityLabel(label)
    }
}

/// Saves the current placements as a layout, into the space the session was
/// opened from or into a new space (with an ARWorldMap for relocalisation).
struct SaveLayoutSheet: View {
    @ObservedObject var controller: ARPlacementController
    @EnvironmentObject private var spaces: SpaceStore
    @Environment(\.dismiss) private var dismiss

    @State private var spaceName = "My room"
    @State private var layoutName = "Option A"
    @State private var saving = false
    @State private var error: String?

    private var existingSpace: SavedSpace? { controller.savedSpaceID.flatMap { spaces.space(id: $0) } }

    var body: some View {
        NavigationStack {
            Form {
                if let space = existingSpace {
                    Section("Space") { Text(space.name) }
                } else {
                    Section {
                        TextField("Space name", text: $spaceName)
                    } header: {
                        Text("New space")
                    } footer: {
                        Text(controller.mapping.isGoodForSaving
                             ? "The AR map is good: you can reopen this space later and the case will reappear in the same spot."
                             : "Walk around a little more first so the AR map can be saved reliably (\(controller.mapping.displayName)).")
                    }
                }
                Section("Layout") {
                    TextField("Layout name", text: $layoutName)
                    Text("\(controller.items.count) item(s) with their current clearance results")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let error {
                    Section { Text(error).foregroundStyle(Theme.danger) }
                }
            }
            .navigationTitle("Save placement")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }
                        .disabled(saving || controller.items.isEmpty)
                }
            }
            .onAppear {
                if let space = existingSpace { layoutName = "Option \(space.layouts.count + 1)" }
            }
        }
    }

    private func save() async {
        saving = true
        error = nil
        defer { saving = false }
        let placements = controller.currentPlacements()
        var space = existingSpace ?? SavedSpace(name: spaceName.isEmpty ? "My room" : spaceName)

        // Save or refresh the world map so the space can be relocalised.
        do {
            let map = try await controller.captureWorldMap()
            try spaces.saveWorldMap(map, for: space.id)
            space.hasWorldMap = true
        } catch {
            if !space.hasWorldMap {
                self.error = "Placements saved, but the AR map could not be captured yet (\(error.localizedDescription)). The layout can still be compared."
            }
        }

        if existingSpace == nil {
            space.summary = "Saved from live AR"
            spaces.save(space)
        } else {
            spaces.save(space)
        }
        let layout = PlacementLayout(name: layoutName.isEmpty ? "Layout" : layoutName, placements: placements)
        // Further saves in this session go to the same space.
        controller.savedSpaceID = space.id
        spaces.upsert(layout: layout, in: space.id)
        if let message = spaces.lastError { error = message }
        if error == nil { dismiss() }
    }
}
