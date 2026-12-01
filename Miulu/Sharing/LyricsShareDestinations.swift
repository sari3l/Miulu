#if os(iOS)
import SwiftUI
import UIKit
import MessageUI
import Messages

enum LyricsShareDestination { case messages, mail, more }

struct LyricsShareRequest: Identifiable {
    let item: MusicShareItem
    let destination: LyricsShareDestination
    var id: UUID { item.id }
}

/// Public direct composers belong in the page. The system activity controller
/// remains a normal modal, opened only by More, never a clipped embedded dock.
struct LyricsShareDestinations: View {
    let onSelect: (LyricsShareDestination) -> Void
    @State private var canMessage = MFMessageComposeViewController.canSendText()
    @State private var canMail = MFMailComposeViewController.canSendMail()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 24) {
                if canMessage {
                    destination("信息", symbol: "message.fill", color: .green, target: .messages)
                }
                if canMail {
                    destination("邮件", symbol: "envelope.fill", color: .blue, target: .mail)
                }
                destination("更多", symbol: "ellipsis", color: .secondary, target: .more)
            }
            .padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 12)
        }
        .scrollIndicators(.hidden)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("lyricsShareDestinations")
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { updateAvailability() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .MFMessageComposeViewControllerTextMessageAvailabilityDidChange)) { _ in
            updateAvailability()
        }
    }

    private func destination(_ title: String, symbol: String, color: Color, target: LyricsShareDestination) -> some View {
        Button { onSelect(target) } label: {
            VStack(spacing: 9) {
                Image(systemName: symbol)
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(target == .more ? Color.primary : .white)
                    .frame(width: 60, height: 60)
                    .background(target == .more ? Color.secondary.opacity(0.18) : color,
                                in: .rect(cornerRadius: 15))
                Text(title).font(.subheadline).foregroundStyle(.primary)
            }
            .frame(minWidth: 64)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityHint(target == .more ? "选择分享对象" : "打开编辑器，确认后发送")
        .accessibilityIdentifier("lyricsShareDestination-\(title)")
    }

    private func updateAvailability() {
        canMessage = MFMessageComposeViewController.canSendText()
        canMail = MFMailComposeViewController.canSendMail()
    }
}

struct LyricsShareDestinationSheet: View {
    let request: LyricsShareRequest
    let onFinish: (String?) -> Void

    var body: some View {
        switch request.destination {
        case .messages:
            if MFMessageComposeViewController.canSendText() {
                LyricsMessageComposer(item: request.item, onFinish: onFinish).ignoresSafeArea()
            } else {
                MusicActivitySheet(item: request.item)
            }
        case .mail:
            if MFMailComposeViewController.canSendMail() {
                LyricsMailComposer(item: request.item, onFinish: onFinish).ignoresSafeArea()
            } else {
                MusicActivitySheet(item: request.item)
            }
        case .more:
            MusicActivitySheet(item: request.item)
        }
    }
}

private struct LyricsMessageComposer: UIViewControllerRepresentable {
    let item: MusicShareItem
    let onFinish: (String?) -> Void

    func makeUIViewController(context: Context) -> MFMessageComposeViewController {
        let controller = MFMessageComposeViewController()
        controller.messageComposeDelegate = context.coordinator
        if let message = LyricsMessagePayload.message(for: item) {
            // Send the actual card, not a URL that requires a website preview fetch.
            // MiuluMessages handles taps on the received message.
            controller.message = message
        } else if MFMessageComposeViewController.canSendAttachments(), let data = item.imageData,
                  controller.addAttachmentData(data, typeIdentifier: "public.png", filename: "Miulu.png") {
            // Local-only tracks have no public identity and cannot promise playback.
            controller.body = nil
        } else {
            Task { @MainActor in onFinish("无法添加歌词卡片，请重试。") }
        }
        return controller
    }
    func updateUIViewController(_ controller: MFMessageComposeViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }
    final class Coordinator: NSObject, MFMessageComposeViewControllerDelegate {
        let onFinish: (String?) -> Void
        init(onFinish: @escaping (String?) -> Void) { self.onFinish = onFinish }
        func messageComposeViewController(_ controller: MFMessageComposeViewController, didFinishWith result: MessageComposeResult) {
            onFinish(result == .failed ? "信息未能发送，请重试。" : nil)
        }
    }
}

enum LyricsMessagePayload {
    static func message(for item: MusicShareItem) -> MSMessage? {
        guard let url = item.url, let link = MusicContentLink(url: url), link.kind == .lyrics,
              link.excerpt == item.text, let data = item.imageData, let image = UIImage(data: data) else { return nil }
        let layout = MSMessageTemplateLayout()
        layout.image = image
        // The artwork already includes lyrics, song, artist, logo and play affordance.
        // Leaving captions empty avoids an extra footer outside the designed card.
        let message = MSMessage()
        message.layout = layout
        message.url = link.url
        message.summaryText = "\(item.title) · Miulu 歌词"
        message.accessibilityLabel = "\(item.text)，\(item.title)，在 Miulu 中播放"
        return message
    }
}

private struct LyricsMailComposer: UIViewControllerRepresentable {
    let item: MusicShareItem
    let onFinish: (String?) -> Void

    func makeUIViewController(context: Context) -> MFMailComposeViewController {
        let controller = MFMailComposeViewController()
        controller.mailComposeDelegate = context.coordinator
        controller.setSubject("\(item.title) · Miulu")
        controller.setMessageBody([item.text, item.url?.absoluteString].compactMap { $0 }.joined(separator: "\n\n"), isHTML: false)
        if let data = item.imageData {
            controller.addAttachmentData(data, mimeType: "image/png", fileName: "Miulu.png")
        }
        return controller
    }
    func updateUIViewController(_ controller: MFMailComposeViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }
    final class Coordinator: NSObject, MFMailComposeViewControllerDelegate {
        let onFinish: (String?) -> Void
        init(onFinish: @escaping (String?) -> Void) { self.onFinish = onFinish }
        func mailComposeController(_ controller: MFMailComposeViewController, didFinishWith result: MFMailComposeResult, error: (any Error)?) {
            onFinish(result == .failed ? "邮件未能发送，请重试。" : nil)
        }
    }
}
#endif
