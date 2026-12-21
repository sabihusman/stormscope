import SwiftUI
import UIKit

@main
struct StormScopeApp: App {
    @State private var model = AppModel()
    @State private var map = MapModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(map)
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { model.becameActive() }
                }
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    /// The light/dark choice: "light", "dark", or "" (none yet: follow the phone's setting).
    @AppStorage(EclipseChoice.key) private var storedTheme = ""
    /// The eclipse switch's state: the app's one source of truth for light or dark.
    @State private var eclipse = Eclipse(dark: EclipseChoice.resolve(
        stored: UserDefaults.standard.string(forKey: EclipseChoice.key) ?? "", system: RootView.systemScheme) == .dark)

    var body: some View {
        // The theme follows `showsDark`, which flips at totality, under the full veil (never `target`).
        let colors = eclipse.showsDark ? AppColors.dark : AppColors.light
        VStack(spacing: 0) {
            AppHeader(eclipse: eclipse, colors: colors)
                // Above the content, so the switch's warm glow at totality spills over the veiled screen instead of
                // being cut off along the header's bottom edge.
                .zIndex(1)
            tabs
                // Everything under the header dims to near-black by totality, where the theme is swapped unseen.
                .overlay(EclipseVeil(eclipse: eclipse).ignoresSafeArea())
        }
        .background(colors.background.ignoresSafeArea())
        .preferredColorScheme(eclipse.showsDark ? .dark : .light)
        // Sheets read it from here to follow the switch while they are open.
        .environment(eclipse)
        .onAppear {
            eclipse.style = .stormScope
            eclipse.onChoose = { storedTheme = $0 ? "dark" : "light" }
        }
        // Until the person chooses, follow the phone's setting; checked whenever the app comes back.
        .onChange(of: scenePhase) {
            if scenePhase == .active && storedTheme.isEmpty { eclipse.follow(dark: Self.systemScheme == .dark) }
        }
    }

    /// The phone's own light/dark setting (the screen's, which the app's `preferredColorScheme` does not change).
    static var systemScheme: ColorScheme {
        let style = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen.traitCollection.userInterfaceStyle
            ?? UITraitCollection.current.userInterfaceStyle
        return style == .dark ? .dark : .light
    }

    private var tabs: some View {
        @Bindable var model = model
        return TabView(selection: $model.tab) {
            Tab("Now", systemImage: "cloud.sun", value: AppModel.Tab.now) { NowScreen() }
            Tab("Map", systemImage: "map", value: AppModel.Tab.map) { MapScreen() }
            Tab("Trip", systemImage: "car", value: AppModel.Tab.trip) { ComingSoon(title: "Trip", detail: "Forecast, hazards and road-ice reports along a route arrive in a later phase.") }
            Tab("More", systemImage: "ellipsis.circle", value: AppModel.Tab.more) { MoreScreen() }
        }
        .tabViewStyle(.sidebarAdaptable)
        .sheet(isPresented: $model.pickerOpen) {
            PlacePicker()
                .interactiveDismissDisabled(model.place == nil)
                .followsEclipse()
        }
    }
}

struct ComingSoon: View {
    let title: String
    let detail: String
    var body: some View {
        NavigationStack {
            ContentUnavailableView(title, systemImage: "hammer", description: Text(detail))
                .navigationTitle(title)
        }
    }
}
