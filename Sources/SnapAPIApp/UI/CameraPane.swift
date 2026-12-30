import SnapCore
import FermiumUI
import SwiftUI

/// Which camera, and at which size.
struct CameraPane: View {
    @Bindable var model: AppModel

    var body: some View {
        PaneForm {
            if model.access != .granted {
                Section {
                    AccessRow(symbol: "web.camera", title: "Camera access",
                              text: model.access == .denied ? "Turned off in System Settings" : "Used only while taking a snapshot",
                              access: model.access) { model.allowCamera() }
                        .padding(.horizontal, -16)
                }
            }
            Section {
                Picker("Camera", selection: Binding(get: { model.settings.cameraID }, set: { model.choose(camera: $0) })) {
                    Text("Automatic").tag(String?.none)
                    Divider()
                    ForEach(model.cameras) { Text($0.name).tag(String?.some($0.id)) }
                    if let id = model.settings.cameraID, model.camera == nil {
                        Text("\(model.settings.cameraName ?? "Camera"), not connected").tag(String?.some(id))
                    }
                }
                Picker("Size", selection: $model.settings.format) {
                    Text("Automatic").tag(CaptureFormat?.none)
                    formats("Video", .video)
                    formats("Photo", .photo)
                    if let f = model.settings.format, model.camera?.formats.contains(f) != true { Text(f.title).tag(CaptureFormat?.some(f)) }
                }
            } footer: {
                if model.cameras.isEmpty {
                    Note("No camera found", isProblem: true)
                } else if model.settings.format == nil {
                    Note("Automatic takes the largest video size")
                }
            }
        }
        .onAppear { model.refreshCameras() }
    }

    @ViewBuilder
    private func formats(_ title: String, _ kind: CaptureFormat.Kind) -> some View {
        let list = model.camera?.formats.filter { $0.kind == kind } ?? []
        if !list.isEmpty {
            Section(title) { ForEach(list) { Text($0.title).tag(CaptureFormat?.some($0)) } }
        }
    }
}
