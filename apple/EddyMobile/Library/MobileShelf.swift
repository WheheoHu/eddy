import EddyKit
import SwiftUI

/// The library and the collection lists in Feeds share entries and reading state.
struct MobileShelf: View {
    let engine: EddyEngine
    let volumes: [MobileVolume]
    let covers: Bool
    let selectedID: String?
    let open: (MobileVolume) -> Void
    let translationRules: (SourceView) -> Void
    @State private var images = MobileImageCache()

    var body: some View {
        ScrollView {
            if covers {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130, maximum: 198), spacing: 14, alignment: .top)], spacing: 22) {
                    entries
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            } else {
                LazyVStack(spacing: 4) { entries }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 8)
            }
        }
        .overlay {
            if volumes.isEmpty {
                ContentUnavailableView("Nothing Here", systemImage: "books.vertical")
            }
        }
    }

    private var entries: some View {
        ForEach(volumes) { volume in
            let chosen = selectedID == volume.id
            Button { open(volume) } label: {
                if covers {
                    VStack(alignment: .leading, spacing: 6) {
                        MobileVolumeCover(engine: engine, images: images, volume: volume, selected: chosen)
                        Text(volume.title)
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(Theme.text1)
                            .lineLimit(2)
                        details(volume)
                    }
                } else {
                    row(volume, chosen: chosen)
                }
            }
            .buttonStyle(.plain)
            .multilineTextAlignment(.leading)
            .accessibilityLabel(Text(volume.title))
            .accessibilityValue(Text([volume.byline, volume.extent, volume.status].filter { !$0.isEmpty }.joined(separator: ", ")))
            .accessibilityAddTraits(chosen ? .isSelected : [])
            .contextMenu {
                if let feed = volume.source {
                    MobileSubscriptionMenu(feed: feed, translationRules: translationRules)
                }
            }
            if !covers, volume.id != volumes.last?.id {
                Rectangle().fill(Theme.line).frame(height: 0.5).padding(.leading, 42)
            }
        }
    }

    private func row(_ volume: MobileVolume, chosen: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            MobileFeedIcon(sourceID: volume.source?.id, size: 20, fallback: volume.symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.text2)
            VStack(alignment: .leading, spacing: 5) {
                Text(volume.title)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Theme.text1)
                    .lineLimit(2)
                if !volume.byline.isEmpty {
                    Text(volume.byline)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.text2)
                        .lineLimit(1)
                }
                details(volume)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .background(chosen ? Theme.track : Color.clear, in: RoundedRectangle(cornerRadius: Theme.Radius.row))
        .contentShape(Rectangle())
    }

    private func details(_ volume: MobileVolume) -> some View {
        HStack(spacing: 4) {
            Text(volume.extent)
            Spacer(minLength: 0)
            if volume.inProgress {
                Circle().stroke(Theme.track, lineWidth: 2)
                    .overlay {
                        Circle().trim(from: 0, to: volume.progress)
                            .stroke(Theme.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    .frame(width: 10, height: 10)
                    .padding(.trailing, 2)
            }
            if volume.entry != nil && volume.readingState == .read {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.ok)
            }
            Text(volume.status)
                .foregroundStyle(volume.source != nil && volume.unread > 0 ? Theme.accent : Theme.text2)
        }
        .font(.system(size: 12, weight: .semibold).monospacedDigit())
        .foregroundStyle(Theme.text2)
        .lineLimit(1)
        .minimumScaleFactor(0.78)
    }
}
