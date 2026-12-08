import SwiftUI

struct RootView: View {
    @Bindable private var model = AppModel.shared
    private let settings = AppSettings.shared

    var body: some View {
        Group {
            if let workspace = model.workspace {
                WorkspaceView(workspace: workspace)
                    .id(workspace.root)
            } else {
                DashboardView()
            }
        }
        .background(WindowConfigurator())
        .task {
            // UI tests start with a fresh user; the welcome sheet would cover the
            // dashboard controls they exercise. Test the sheet in dedicated tests.
            if !AppPaths.isTesting && !settings.firstRunDone && model.workspace == nil {
                model.showWelcome = true
            }
            await model.detectTex()
        }
        .sheet(isPresented: $model.showWelcome) { WelcomeSheet() }
        .sheet(isPresented: $model.showNewProject) { NewProjectSheet() }
        .alert("Verso", isPresented: Binding(get: { model.alertMessage != nil }, set: { if !$0 { model.alertMessage = nil } })) {
            Button("OK") { model.alertMessage = nil }
        } message: {
            Text(model.alertMessage ?? "")
        }
        .alert("LaTeX toolchain not found", isPresented: $model.texMissingAlert) {
            Button("Re-check") {
                Task {
                    await model.detectTex(force: true)
                    if model.tex.available { await model.workspace?.compile() }
                }
            }
            Button("Get MacTeX") { NSWorkspace.shared.open(URL(string: "https://www.tug.org/mactex/")!) }
            Button("OK", role: .cancel) {}
        } message: {
            Text("Verso needs a TeX distribution with latexmk. Install MacTeX (tug.org/mactex) and re-check.")
        }
    }
}

/// The app icon as a view.
struct AppLogo: View {
    var size: CGFloat
    var body: some View {
        Image("Logo")
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.2237, style: .continuous))
    }
}

/// Content starts below the toolbar instead of scrolling underneath it, so pane
/// backgrounds (file list, tab bar, PDF) never show through the title bar.
private struct WindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { WindowObservingView() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class WindowObservingView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.styleMask.remove(.fullSizeContentView)
            window.titlebarAppearsTransparent = false
            window.titlebarSeparatorStyle = .line
        }
    }
}
