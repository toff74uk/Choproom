import SwiftUI
@main struct LightStudioApp: App {
    @AppStorage("openCircuitDemo") private var demo=false
    var body: some Scene {
        WindowGroup {
            ProjectWindow(demo:demo,switchProject:{demo.toggle()}).id(demo)
                .preferredColorScheme(.dark)
        }
    }
}
private struct ProjectWindow:View {
    @StateObject private var studio:Studio
    @Environment(\.scenePhase) private var phase
    let demo:Bool
    let switchProject:()->Void
    init(demo:Bool,switchProject:@escaping ()->Void) {
        self.demo=demo;self.switchProject=switchProject
        _studio=StateObject(wrappedValue:Studio(factoryDemo:demo))
    }
    var body:some View {
        Console(studio:studio,initialPage:demo ? .arrange:.clips,projectAction:{
            studio.suspend();switchProject()
        },projectLabel:demo ? "Return to main project":"Open Disco Circuit demo")
        .task{await studio.open()}
        .onChange(of:phase){next in
            if next == .active{studio.midiActive=true}
            if next == .background{studio.suspend()}
        }
    }
}
