import EddyKit
import Observation
import SwiftUI

enum MobileAction: String, Identifiable {
    case settings, web, feed, video, jobs
    var id: String { rawValue }

    var title: String {
        switch self {
        case .settings: "Settings"
        case .web: "Add Web URL"
        case .feed: "Add Feed"
        case .video: "Add Video"
        case .jobs: "Video2Book Jobs"
        }
    }
}

struct MobileActionSheet: View {
    let action: MobileAction
    @Environment(MobileModel.self) private var store
    let saved: (String) -> Void
    let subscribed: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var submitted: VideoJobView?
    @State private var addingVideo = false
    @State private var settings = false

    var body: some View {
        Group {
            if action == .settings {
                MobileAccounts()
            } else if !addingVideo && (action == .jobs || submitted != nil) {
                MobileVideoJobs(submitted: submitted,
                                newVideo: { addingVideo = true }, settings: { settings = true }) { item in
                    dismiss()
                    store.changed()
                    saved(item)
                }
            } else {
                MobileAddForm(action: addingVideo ? .video : action,
                              settings: { settings = true }, saved: { id in
                    dismiss()
                    store.changed()
                    saved(id)
                }, subscribed: { id in
                    dismiss()
                    store.changed()
                    subscribed(id)
                }, queued: { job in
                    submitted = job
                    addingVideo = false
                })
            }
        }
        .sheet(isPresented: $settings) {
            MobileAccounts()
        }
    }
}

/// The core's error strings may contain URLs and upstream responses. Show only
/// known categories and the operation-specific fallback supplied by the caller.
@MainActor @Observable
final class MobileSheetRequest {
    var working: String?
    var notice: String?
    var problem: String?

    func run(_ label: String, failure: String, perform: @escaping @MainActor () async throws -> Void) {
        guard working == nil else { return }
        working = label
        notice = nil
        problem = nil
        Task {
            defer { working = nil }
            do {
                try await perform()
            } catch EddyError.Offline(message: _) {
                notice = "The sync server is offline. You can keep reading on this device."
            } catch EddyError.Unauthorized(message: _) {
                problem = "The server declined this request. Check your pairing in Settings."
            } catch EddyError.UpgradeRequired(message: _) {
                problem = "This device and server need compatible versions of Eddy."
            } catch EddyError.NotConfigured(message: _) {
                problem = "Check the account connection in Settings."
            } catch {
                problem = failure
            }
        }
    }
}

struct MobileRequestFeedback: View {
    let request: MobileSheetRequest

    var body: some View {
        if let working = request.working {
            HStack { ProgressView(); Text(working).font(.callout) }
        } else if let problem = request.problem {
            Text(problem).font(.callout).foregroundStyle(Theme.danger)
        } else if let notice = request.notice {
            Text(notice).font(.callout).foregroundStyle(Theme.text2)
        }
    }
}

struct MobileActionPage<Fields: View, Controls: View>: View {
    let title: String
    let request: MobileSheetRequest
    @ViewBuilder let fields: () -> Fields
    @ViewBuilder let controls: () -> Controls
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                fields()
            }
            .frame(maxWidth: 520, alignment: .leading)
            .padding(22)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                MobileRequestFeedback(request: request)
                HStack {
                    Button("Close") { dismiss() }.paneAction()
                    Spacer()
                    controls()
                }
            }
            .frame(maxWidth: 520)
            .padding(.horizontal, 22)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .background(Theme.page)
        }
        .background(Theme.page)
        .disabled(request.working != nil)
        .interactiveDismissDisabled(request.working != nil)
        .presentationDragIndicator(.visible)
    }
}

extension View {
    func mobileInput() -> some View {
        textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .padding(.horizontal, 13)
            .frame(minHeight: 48)
            .background(Theme.track, in: RoundedRectangle(cornerRadius: 12))
    }

    func mobileHint() -> some View {
        font(.subheadline).foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true)
    }
}

extension String {
    var mobileTrimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }

    var mobileAddress: String? {
        let value = mobileTrimmed
        guard let url = URL(string: value), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), url.host?.isEmpty == false,
              url.user == nil, url.password == nil else { return nil }
        return value
    }
}
