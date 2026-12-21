import SwiftUI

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

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.tab) {
            Tab("Now", systemImage: "cloud.sun", value: AppModel.Tab.now) { NowScreen() }
            Tab("Map", systemImage: "map", value: AppModel.Tab.map) { MapScreen() }
            Tab("Trip", systemImage: "car", value: AppModel.Tab.trip) { ComingSoon(title: "Trip", detail: "Forecast, hazards and road-ice reports along a route arrive in a later phase.") }
            Tab("More", systemImage: "ellipsis.circle", value: AppModel.Tab.more) { MoreScreen() }
        }
        .tabViewStyle(.sidebarAdaptable)
        .sheet(isPresented: $model.pickerOpen) {
            PlacePicker()
                .interactiveDismissDisabled(model.place == nil)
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
