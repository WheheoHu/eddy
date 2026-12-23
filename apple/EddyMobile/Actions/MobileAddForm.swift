import EddyKit
import SwiftUI

struct MobileAddForm: View {
    let action: MobileAction
    @Environment(MobileModel.self) private var store
    private var status: StatusView? { store.status }
    let settings: () -> Void
    let saved: (String) -> Void
    let subscribed: (String) -> Void
    let queued: (VideoJobView) -> Void

    @State private var request = MobileSheetRequest()
    @State private var address = ""
    @State private var folder = ""
    @State private var folders: [String] = []
    @State private var language = ""

    private var needsConnection: Bool {
        switch action {
        case .feed: status?.mode != .server && status?.mode != .standalone
        case .video: status?.mode != .server
        default: false
        }
    }

    private var submitTitle: String {
        switch action {
        case .feed: "Subscribe"
        case .video: "Queue on Server"
        default: "Save"
        }
    }

    var body: some View {
        MobileActionPage(title: action.title, request: request) {
            if needsConnection {
                Text(action == .feed
                     ? "Connect FreshRSS or pair with a sync server to subscribe."
                     : "Pair with an Eddy server that supports video conversion to turn a video into a book.")
                    .mobileHint()
            }
            TextField(action == .feed ? "Feed or website URL" : "https://…", text: $address)
                .keyboardType(.URL)
                .textContentType(.URL)
                .accessibilityLabel(action == .video ? "Video URL" : (action == .feed ? "Feed URL" : "Web URL"))
                .mobileInput()
            if !address.mobileTrimmed.isEmpty && address.mobileAddress == nil {
                Text("Enter an HTTP or HTTPS address without a username or password.").mobileHint()
            }
            if action == .feed {
                HStack {
                    TextField("Folder (optional)", text: $folder).mobileInput()
                    if !folders.isEmpty {
                        Menu {
                            Button("No Folder") { folder = "" }
                            ForEach(folders, id: \.self) { name in
                                Button(name) { folder = name }
                            }
                        } label: {
                            Label("Choose Folder", systemImage: "folder")
                        }
                        .labelStyle(.iconOnly)
                        .paneButton()
                    }
                }
                Text("FreshRSS can find a feed from a website address. Choose an existing folder or enter a new name.")
                    .mobileHint()
            } else if action == .video {
                Text("Book Language").font(.headline)
                TextField("Server default", text: $language)
                    .accessibilityLabel("Book Language")
                    .mobileInput()
                Text("The server receives the video URL and creates a book in the background. You can follow it in Video2Book Jobs.")
                    .mobileHint()
            }
        } controls: {
            if needsConnection {
                Button("Settings", action: settings).paneAction(prominent: true)
            } else {
                Button(submitTitle, action: submit)
                    .paneAction(prominent: true)
                    .disabled(address.mobileAddress == nil)
            }
        }
        .onAppear {
            guard action == .feed, let engine = store.engine else { return }
            let sources = (try? engine.sources()) ?? []
            folders = Array(Set(sources.filter { !$0.saved }.compactMap(\.category))).sorted()
        }
    }

    private func submit() {
        guard let url = address.mobileAddress, !needsConnection else { return }
        switch action {
        case .web:
            request.run("Saving page…", failure: "Couldn’t save this page. Check the URL and your connection.") {
                guard let engine = store.engine else { throw CancellationError() }
                let item = try await engine.saveUrl(url: url)
                saved(item.id)
            }
        case .feed:
            let name = folder.mobileTrimmed
            request.run("Subscribing…", failure: "Couldn’t subscribe. Check the address and your FreshRSS account.") {
                guard let engine = store.engine else { throw CancellationError() }
                let result = try await engine.addFeed(url: url, folder: name.isEmpty ? nil : name)
                subscribed(result.sourceId)
            }
        case .video:
            let target = language.mobileTrimmed
            let options = StartVideoJobRequestView(
                source: url, target: .server, pipeline: nil, transcriptPolicy: nil,
                targetLanguage: target.isEmpty ? nil : target, cookiesFromBrowser: nil
            )
            request.run("Submitting video…", failure: "Couldn’t queue this video. Check the URL and server video settings.") {
                guard let engine = store.engine else { throw CancellationError() }
                queued(try await engine.startVideoJob(request: options))
            }
        case .jobs, .settings: break
        }
    }
}
