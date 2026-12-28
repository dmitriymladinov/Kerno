import AppKit
import SwiftUI

@MainActor
final class ClipboardSharing: ObservableObject {
    struct Menu {
        let title: String
        let transfer: ClipboardTransfer
        let services: [NSSharingService]
        var items: [Any] { transfer.writers }
        var size: CGSize { CGSize(width: 244, height: 123 + 28 * min(9, services.count)) }
    }
    @Published private(set) var menu: Menu?

    func open(_ entries: [ClipboardEntry], imageURL: (ClipboardEntry) -> URL?) {
        let transfer = ClipboardTransfer(entries: entries, imageURL: imageURL)
        guard let first = entries.first, !transfer.writers.isEmpty else { return }
        let title = entries.count == 1 ? first.historyTitle :
            AppStrings.t("Выбрано \(entries.count)", "\(entries.count) selected")
        // Keep the payload stable while the pointer travels from the row to the service.
        menu = Menu(title: title, transfer: transfer,
                    services: NSSharingService.sharingServices(forItems: transfer.writers))
    }

    func close() {
        if menu != nil { menu = nil }
    }
}

struct ClipboardShareOverlay: View {
    @ObservedObject var sharing: ClipboardSharing
    let detailWidth: CGFloat

    var body: some View {
        if let menu = sharing.menu {
            ZStack(alignment: .bottomTrailing) {
                Color.clear.contentShape(Rectangle()).onTapGesture { sharing.close() }
                let buttonIndex = menu.transfer.text != nil ? 2 : 1
                let inset = detailWidth + ClipboardWidth.detailInset - (15 + CGFloat(buttonIndex) * 38) - 122
                ShareSurface(menu: menu, close: sharing.close)
                    .frame(width: menu.size.width, height: menu.size.height)
                    .shadow(color: Color.black.opacity(0.24), radius: 14, y: 5)
                    .padding(.trailing, inset).padding(.bottom, 63)
            }
        }
    }
}

private struct ShareSurface: NSViewRepresentable {
    let menu: ClipboardSharing.Menu
    let close: () -> Void
    func makeNSView(context: Context) -> NSHostingView<ShareList> {
        let host = NSHostingView(rootView: ShareList(menu: menu, close: close))
        host.wantsLayer = true
        host.sizingOptions = []
        host.setFrameSize(menu.size)
        ClipboardMotion.enter(host)
        return host
    }
    func updateNSView(_ nsView: NSHostingView<ShareList>, context: Context) {}
}

private struct ShareList: View {
    let menu: ClipboardSharing.Menu
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Label(menu.title, systemImage: "square.and.arrow.up")
                .lineLimit(1).font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 9).frame(height: 36)
            Divider().padding(.vertical, 3)
            if !menu.services.isEmpty {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(menu.services.indices, id: \.self) { index in
                            let service = menu.services[index]
                            ShareAction(icon: service.image, label: service.title) {
                                close()
                                service.perform(withItems: menu.items)
                            }
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: 28 * CGFloat(min(9, menu.services.count)))
                Divider().padding(.vertical, 3)
            }
            ShareAction(icon: NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil),
                        label: AppStrings.t("Скопировать", "Copy")) {
                ClipboardVault.shared.restore(menu.transfer.writers, autoPaste: false, dismissPanel: close)
            }
            SystemShareButton(items: menu.items).frame(height: 28).padding(.horizontal, 8)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.thickMaterial, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5))
    }
}

private struct ShareAction: View {
    let icon: NSImage?
    let label: String
    let perform: () -> Void
    @State private var inside = false
    var body: some View {
        Button(action: perform) {
            HStack(spacing: 8) {
                if let icon { Image(nsImage: icon).resizable().scaledToFit().frame(width: 16, height: 16) }
                Text(label).font(.system(size: 13)).lineLimit(1)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            .background(Color(nsColor: .controlAccentColor).opacity(inside ? 0.24 : 0), in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { inside = $0 }
    }
}

// Keep access to system suggestions and extensions. AppKit expects the picker on mouseDown.
private struct SystemShareButton: NSViewRepresentable {
    let items: [Any]
    final class More: NSButton {
        var items: [Any] = []
        var picker: NSSharingServicePicker?
        override func mouseDown(with event: NSEvent) { present() }
        override func performClick(_ sender: Any?) { present() }
        func present() {
            picker = NSSharingServicePicker(items: items)
            picker?.show(relativeTo: bounds, of: self, preferredEdge: .maxY)
        }
    }
    func makeNSView(context: Context) -> More {
        let button = More()
        button.title = "  " + AppStrings.t("Ещё…", "More…")
        button.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.alignment = .left
        button.isBordered = false
        button.items = items
        return button
    }
    func updateNSView(_ button: More, context: Context) {}
}
