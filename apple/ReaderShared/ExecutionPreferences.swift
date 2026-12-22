import EddyKit
import SwiftUI

/// Model execution and display belong to the current installation.
struct ExecutionPreferences: View {
    let engine: EddyEngine
    let role: AiRoleView
    @AppStorage("reader.translationMode") private var layout = "Bilingual"
    @State private var paired = false
    @State private var server = false

    var body: some View {
        if role == .translation {
            Picker("Translation layout", selection: $layout) {
                Text("Bilingual").tag("Bilingual")
                Text("Translation only").tag("Translation")
            }
            .pickerStyle(.menu)
        }
        HStack {
            Text("Prefer")
            Spacer()
            if paired {
                Picker("Prefer", selection: Binding(get: { server }, set: { choice in
                    do {
                        try engine.setServerFirst(role: role, enabled: choice)
                        server = choice
                    } catch { server = engine.serverFirst(role: role) }
                })) {
                    Text("Local").tag(false)
                    Text("Server").tag(true)
                }.labelsHidden().pickerStyle(.menu)
            } else { Text("Local") }
        }
        .onAppear {
            paired = (try? engine.status().mode) == .server
            server = engine.serverFirst(role: role)
        }
        if paired {
            Text("Server can use matching saved articles. Live pages always use Local. Configure Server in Eddy Web.")
                .font(.caption)
        }
    }
}
