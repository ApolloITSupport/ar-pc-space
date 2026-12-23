import SpaceCore
import SwiftUI
import WebKit

/// Finds a case that is not in the catalogue: shows a web search, reads sizes
/// from whichever page is open, and saves the one the user confirms.
struct CaseSearchView: View {
    @EnvironmentObject private var catalog: CatalogStore
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var width: Double?
    @State private var height: Double?
    @State private var depth: Double?
    @State private var found: [FoundDimensions] = []
    @State private var source: SourceReference?
    @State private var saveError: String?
    @State private var webView = WKWebView()
    @FocusState private var typing: Bool

    init(query: String) {
        _name = State(initialValue: query)
    }

    /// The typed size, if every side is plausible for a case.
    private var dimensions: Dimensions? {
        guard let width, let height, let depth,
              [width, height, depth].allSatisfy(DimensionFinder.plausible.contains) else { return nil }
        return Dimensions(width: width, height: height, depth: depth)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                WebPage(webView: webView)
                form
            }
            .navigationTitle("Find a case online")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button { webView.goBack() } label: { Image(systemName: "chevron.backward") }
                        .accessibilityLabel("Back to the previous page")
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { typing = false }
                }
            }
        }
        // Pages often fill in after loading, so keep reading the open one.
        .task {
            var search = URLComponents(string: "https://duckduckgo.com/")!
            search.queryItems = [URLQueryItem(name: "q", value: "\(name) PC case dimensions mm")]
            webView.load(URLRequest(url: search.url!))
            while !Task.isCancelled {
                if let text = try? await webView.evaluateJavaScript("document.body.innerText") as? String {
                    found = Array(DimensionFinder.find(in: text).prefix(6))
                }
                try? await Task.sleep(for: .seconds(1.5))
            }
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 10) {
            if found.isEmpty {
                Text("No size on this page yet. Open a result, ideally the maker's own page, or type the size in.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                Text("Sizes on this page (W × H × D). Tap the right one:").font(.footnote).foregroundStyle(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(found, id: \.self) { f in
                            Button(LengthFormat.dimensions(f.dimensions) + (f.isLabelled ? "" : " ?")) { use(f) }
                                .buttonStyle(.bordered)
                                .tint(f.dimensions == dimensions ? Theme.accent : .gray)
                                .accessibilityHint(f.isLabelled ? "" : "The page does not say which side is which")
                        }
                    }
                }
            }
            TextField("Case name", text: $name).focused($typing)
            HStack {
                field("Width", $width)
                field("Height", $height)
                field("Depth", $depth)
            }
            Label("Sizes found online may not be accurate. Check them against the maker's page. \"?\" means the page doesn't say which side is which.",
                  systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(Theme.estimated)
            if let saveError { Text(saveError).font(.caption).foregroundStyle(Theme.danger) }
            Button(action: save) {
                Label("Add case", systemImage: "plus").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(dimensions == nil || name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .textFieldStyle(.roundedBorder)
        .padding()
        .background(Theme.background)
    }

    private func field(_ label: String, _ value: Binding<Double?>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(label) (mm)").font(.caption2).foregroundStyle(.secondary)
            TextField(label, value: value, format: .number).keyboardType(.decimalPad).focused($typing)
        }
    }

    private func use(_ f: FoundDimensions) {
        typing = false
        width = f.dimensions.width
        height = f.dimensions.height
        depth = f.dimensions.depth
        source = webView.url.map { SourceReference(title: webView.title ?? "Web page", url: $0.absoluteString) }
    }

    private func save() {
        guard let dimensions else { return }
        do {
            try catalog.add(.unverifiedCase(name: name.trimmingCharacters(in: .whitespaces), dimensions: dimensions, source: source))
            dismiss()
        } catch {
            saveError = "Could not save the case: \(error.localizedDescription)"
        }
    }
}

private struct WebPage: UIViewRepresentable {
    let webView: WKWebView

    /// Opens links that ask for a new tab in the same view.
    final class Coordinator: NSObject, WKUIDelegate {
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            webView.load(navigationAction.request)
            return nil
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> WKWebView {
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        return webView
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
