import Messages
import SwiftUI

/// The companion extension lets MessageUI send a real MSMessage and routes
/// received cards to the containing app without relying on the public website.
final class MessagesViewController: MSMessagesAppViewController {
    private var host: UIHostingController<MessageContentView>?
    private var selectedLink: MusicContentLink?
    private var openedURL: URL?
    private var opening = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        showContent()
    }

    override func didBecomeActive(with conversation: MSConversation) {
        super.didBecomeActive(with: conversation)
        select(conversation.selectedMessage)
    }

    override func didSelect(_ message: MSMessage, conversation: MSConversation) {
        super.didSelect(message, conversation: conversation)
        select(message)
    }

    override func willResignActive(with conversation: MSConversation) {
        super.willResignActive(with: conversation)
        openedURL = nil
    }

    private func select(_ message: MSMessage?) {
        selectedLink = message?.url.flatMap(MusicContentLink.init(url:)).flatMap { $0.kind == .lyrics ? $0 : nil }
        showContent()
        // Opening the composer must never interrupt playback or open the app again.
        guard let message, !message.isPending, let link = selectedLink, openedURL != link.appURL else { return }
        openApp()
    }

    private func openApp() {
        guard !opening, let context = extensionContext else { return }
        let url = selectedLink?.appURL ?? URL(string: "miulu://")!
        opening = true
        openedURL = url
        context.open(url) { [weak self] success in
            Task { @MainActor in
                guard let self else { return }
                self.opening = false
                if !success {
                    self.openedURL = nil
                    self.showContent(error: "未能打开 Miulu，请重试。")
                }
            }
        }
    }

    private func showContent(error: String? = nil) {
        let content = MessageContentView(link: selectedLink, error: error) { [weak self] in self?.openApp() }
        if let host {
            host.rootView = content
        } else {
            let host = UIHostingController(rootView: content)
            self.host = host
            addChild(host)
            host.view.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(host.view)
            NSLayoutConstraint.activate([
                host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                host.view.topAnchor.constraint(equalTo: view.topAnchor),
                host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
            ])
            host.didMove(toParent: self)
        }
    }
}

private struct MessageContentView: View {
    let link: MusicContentLink?
    let error: String?
    let openApp: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let link {
                    Text(link.excerpt).font(.title3.bold())
                    Text(link.title).font(.headline)
                    Text(link.subtitle).font(.subheadline).foregroundStyle(.secondary)
                } else {
                    Text("Miulu").font(.title2.bold())
                    Text("在 Miulu 中选择歌词，分享给朋友。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                if let error { Text(error).font(.footnote).foregroundStyle(.secondary) }
                Button(link == nil ? "打开 Miulu" : "在 Miulu 中播放", systemImage: "play.fill", action: openApp)
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("messageOpenMiulu")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
        }
    }
}
