import EddyKit
import SwiftUI

struct MobileVideoJobs: View {
    @Environment(MobileModel.self) private var store
    private var status: StatusView? { store.status }
    let submitted: VideoJobView?
    let newVideo: () -> Void
    let settings: () -> Void
    let open: (String) -> Void

    @State private var request = MobileSheetRequest()
    @State private var loaded: [VideoJobView]?
    @State private var pendingCancellation: VideoJobView?

    private var jobs: [VideoJobView] {
        loaded ?? submitted.map { [$0] } ?? []
    }

    var body: some View {
        MobileActionPage(title: "Video2Book Jobs", request: request) {
            if status?.mode != .server {
                Text("Pair with an Eddy server in Settings to submit and track video conversions.").mobileHint()
            } else if jobs.isEmpty {
                Text(loaded == nil ? "Load jobs from your Eddy server to check conversion progress." : "There are no video jobs on this server.")
                    .mobileHint()
            } else {
                if loaded == nil {
                    Text("Video submitted. Refresh to see the latest progress and other server jobs.").mobileHint()
                }
                let finished = jobs.filter { $0.status == "succeeded" || $0.status == "canceled" }
                if !finished.isEmpty {
                    Button("Clear Finished") { dismiss(finished) }.paneAction()
                }
                ForEach(jobs, id: \.id) { job in
                    jobRow(job)
                    Divider()
                }
            }
        } controls: {
            if status?.mode == .server {
                Button("Add Video", systemImage: "plus", action: newVideo)
                    .labelStyle(.iconOnly).paneButton()
                Button(loaded == nil && submitted == nil ? "Load Jobs" : "Refresh", action: refresh)
                    .paneAction(prominent: true)
            } else {
                Button("Settings", action: settings).paneAction(prominent: true)
            }
        }
        .confirmationDialog(
            "Cancel this video conversion on the server?",
            isPresented: Binding(get: { pendingCancellation != nil }, set: { if !$0 { pendingCancellation = nil } }),
            titleVisibility: .visible, presenting: pendingCancellation
        ) { job in
            Button("Cancel Conversion", role: .destructive) { update(job, retry: false) }
            Button("Keep Running", role: .cancel) {}
        }
    }

    private func jobRow(_ job: VideoJobView) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            // Before probing, a server may use the original URL as the job title.
            let title = job.title.mobileTrimmed
            Text(title.isEmpty || title == job.source || title.contains("://") ? "Video conversion" : title)
                .font(.headline).lineLimit(3)
            Text(Date(timeIntervalSince1970: Double(job.createdAt) / 1000), format: .dateTime.month().day().hour().minute())
                .font(.caption).foregroundStyle(Theme.text2)
            HStack {
                Text(state(job)).font(.subheadline.weight(.medium))
                Spacer()
                switch job.status {
                case "failed", "canceled":
                    Button("Retry") { update(job, retry: true) }.paneAction()
                case "succeeded":
                    Button("Open Book") { openBook(job) }.paneAction()
                case "queued", "running":
                    Button("Cancel") { pendingCancellation = job }.paneAction()
                default: EmptyView()
                }
                if ["succeeded", "failed", "canceled"].contains(job.status) {
                    Button("Dismiss", systemImage: "xmark") { dismiss([job]) }
                        .labelStyle(.iconOnly).paneButton()
                }
            }
            if (job.status == "queued" || job.status == "running"), job.totalChapters > 0 {
                ProgressView(value: Double(min(job.completedChapters, job.totalChapters)), total: Double(job.totalChapters))
                    .tint(Theme.accent)
                Text("\(job.completedChapters) of \(job.totalChapters) chapters").mobileHint()
            }
        }
    }

    private func dismiss(_ finished: [VideoJobView]) {
        request.run("Dismissing…", failure: "Couldn’t dismiss this job. Refresh to check its status.") {
            guard let engine = store.engine else { throw CancellationError() }
            for job in finished {
                try await engine.dismissVideoJob(id: job.id, target: job.target)
                loaded = jobs.filter { $0.id != job.id }
            }
        }
    }

    private func state(_ job: VideoJobView) -> String {
        switch job.status {
        case "failed": return "Conversion failed"
        case "canceled": return "Canceled"
        case "succeeded": return "Ready in Books"
        default: break
        }
        switch job.phase {
        case .queued: return "Queued"
        case .probing: return "Inspecting video"
        case .transcribing: return "Transcribing"
        case .planningVisuals: return "Planning visuals"
        case .capturingFrames: return "Capturing frames"
        case .writingChapters: return "Writing chapters"
        case .packaging, .completed: return "Finishing book"
        }
    }

    private func refresh() {
        request.run("Loading jobs…", failure: "Couldn’t load video jobs. Check your server connection.") {
            guard let engine = store.engine else { throw CancellationError() }
            let latest = try await engine.videoJobs().filter { $0.target == .server }
            // The engine falls back to local jobs when the server is unreachable.
            if latest.isEmpty, try !engine.status().serverOnline {
                request.notice = "The server is offline. Try refreshing again when it’s available."
                return
            }
            loaded = latest
        }
    }

    private func update(_ job: VideoJobView, retry: Bool) {
        request.run(retry ? "Retrying…" : "Canceling…", failure: "Couldn’t update this job. Refresh to check its status.") {
            guard let engine = store.engine else { throw CancellationError() }
            let result: VideoJobView
            if retry {
                result = try await engine.retryVideoJob(id: job.id, target: .server, fromStage: .resume)
            } else {
                result = try await engine.cancelVideoJob(id: job.id, target: .server)
            }
            loaded = jobs.map { $0.id == job.id ? result : $0 }
        }
    }

    private func openBook(_ job: VideoJobView) {
        request.run("Opening book…", failure: "Couldn’t open the book. Try syncing your library.") {
            guard let engine = store.engine else { throw CancellationError() }
            if let id = job.resultItemId, try engine.item(id: id) != nil {
                open(id)
            } else if let series = job.resultSeriesId,
                      let item = try engine.items(query: ItemQueryView(filter: .series(id: series), unreadOnly: false,
                                                                       keep: [], limit: 1, offset: 0)).first {
                open(item.id)
            } else {
                request.notice = "The book hasn’t synced to this device yet. Refresh your library and try again."
            }
        }
    }
}
