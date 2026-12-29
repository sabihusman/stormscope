import SwiftUI
import UIKit

@main
struct StormScopeApp: App {
    @State private var model = AppModel()
    @State private var map = MapModel()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        AlertPresenter.shared.install()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(map)
                .onAppear { AlertPresenter.openPlan = { model.openPlan(at: $0) } }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { model.becameActive() }
                    if phase == .background { BackgroundAlerts.schedule() }
                }
        }
        .backgroundTask(.appRefresh(BackgroundAlerts.identifier)) {
            await BackgroundAlerts.run(model)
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
    /// The theme the tabs that are not on screen use. They catch up with `showsDark` once the glide is over (or as
    /// soon as one is opened), so the swap at totality re-draws only what can be seen and the glide does not stall.
    @State private var offscreenDark = EclipseChoice.resolve(
        stored: UserDefaults.standard.string(forKey: EclipseChoice.key) ?? "", system: RootView.systemScheme) == .dark
    /// The theme of the tab on screen: it follows `showsDark` a frame later, so the swap's work is split over two
    /// frames (the header and window, then the page) while the veil is still all but opaque (over 99.5 % for about
    /// 35 ms either side of totality). The glide keeps moving instead of pausing for the whole swap.
    @State private var visibleDark = EclipseChoice.resolve(
        stored: UserDefaults.standard.string(forKey: EclipseChoice.key) ?? "", system: RootView.systemScheme) == .dark

    var body: some View {
        // The theme follows `showsDark`, which flips at totality, under the full veil (never `target`).
        let colors = eclipse.showsDark ? AppColors.dark : AppColors.light
        VStack(spacing: 0) {
            AppHeader(eclipse: eclipse, colors: colors)
                // Larger than this, the place's name no longer fits beside its button.
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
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
        .task(id: eclipse.showsDark) {
            guard visibleDark != eclipse.showsDark else { return }
            try? await Task.sleep(for: .milliseconds(16))
            if !Task.isCancelled { visibleDark = eclipse.showsDark }
        }
        // Off-screen tabs take the new theme after the glide (1.8 s, the swap at its middle) has finished.
        .task(id: "offscreen-\(eclipse.showsDark)") {
            guard offscreenDark != eclipse.showsDark else { return }
            try? await Task.sleep(for: .seconds(1.2))
            if !Task.isCancelled { offscreenDark = eclipse.showsDark }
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
            Tab("My day", systemImage: "calendar.day.timeline.left", value: AppModel.Tab.day) { DayScreen().modifier(TabTheme(tab: .day, visibleDark: visibleDark, offscreenDark: offscreenDark)) }
            Tab("Map", systemImage: "map", value: AppModel.Tab.map) { MapScreen().modifier(TabTheme(tab: .map, visibleDark: visibleDark, offscreenDark: offscreenDark)) }
            Tab("Trip", systemImage: "car", value: AppModel.Tab.trip) { TripScreen().modifier(TabTheme(tab: .trip, visibleDark: visibleDark, offscreenDark: offscreenDark)) }
            Tab("More", systemImage: "ellipsis.circle", value: AppModel.Tab.more) { MoreScreen().modifier(TabTheme(tab: .more, visibleDark: visibleDark, offscreenDark: offscreenDark)) }
        }
        .tabViewStyle(.sidebarAdaptable)
        .sheet(isPresented: $model.pickerOpen) {
            PlacePicker()
                .interactiveDismissDisabled(model.place == nil)
                .followsEclipse()
        }
    }
}

/// The theme a tab draws in: the on-screen one (a frame behind the swap) while it is shown; the off-screen one (which
/// catches up after the glide) while it is not.
private struct TabTheme: ViewModifier {
    @Environment(AppModel.self) private var model
    let tab: AppModel.Tab
    let visibleDark: Bool
    let offscreenDark: Bool

    func body(content: Content) -> some View {
        let dark = model.tab == tab ? visibleDark : offscreenDark
        content.environment(\.colorScheme, dark ? .dark : .light)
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
