import SwiftUI
@main struct LightStudioApp: App {
    @AppStorage("activeTrackProject") private var active="main"
    @AppStorage("trackProjectCatalog") private var catalogData=Data()
    private var custom:[TrackProjectEntry]{(try? JSONDecoder().decode([TrackProjectEntry].self,from:catalogData)) ?? []}
    private var projects:[TrackProjectEntry]{
        let builtIn = [TrackProjectEntry(id:"main",name:"My song"), TrackProjectEntry(id:"demo",name:"Disco Circuit")]
        let styles = [TrackProjectEntry(id:"demo-hiphop",name:StyleDemo.hipHop.rawValue+" · Hip-hop"),
                      TrackProjectEntry(id:"demo-rock",name:StyleDemo.rock.rawValue+" · Rock")]
        let legacy = [TrackProjectEntry(id:"legacy-demo",name:"Original demo"), TrackProjectEntry(id:"legacy",name:"Previous workspace (archive)")]
        return builtIn + styles + custom + legacy
    }
    var body:some Scene{
        WindowGroup{
            ProjectWindow(project:active,name:projects.first{$0.id==active}?.name ?? "Untitled",projects:projects,
                          switchProject:{active=$0},newProject:{name in
                let title=String(name.trimmingCharacters(in:.whitespacesAndNewlines).prefix(64))
                let entry=TrackProjectEntry(id:UUID().uuidString,name:title.isEmpty ? "Song "+String(custom.count+1):title)
                if let data=try? JSONEncoder().encode(custom+[entry]){catalogData=data;active=entry.id}
            }).id(active).preferredColorScheme(.dark)
        }
    }
}
private struct ProjectWindow:View{
    @StateObject private var studio:Studio
    @Environment(\.scenePhase) private var phase
    let project:String,name:String,projects:[TrackProjectEntry]
    let switchProject:(String)->Void,newProject:(String)->Void
    private var legacy:Bool{project=="legacy"}
    init(project:String,name:String,projects:[TrackProjectEntry],switchProject:@escaping(String)->Void,newProject:@escaping(String)->Void){
        self.project=project;self.name=name;self.projects=projects;self.switchProject=switchProject;self.newProject=newProject
        let old=project=="legacy"
        let demo=project=="demo" || project=="legacy-demo"
        if project=="legacy-demo" {
            let root=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("LightStudio/TrackSongs/OriginalDemo",isDirectory:true)
            _studio=StateObject(wrappedValue:Studio(folder:root,factoryDemo:true,trackFirst:true,migrateOriginalDemo:true))
        }else if old || demo || project=="main"{
            _studio=StateObject(wrappedValue:Studio(factoryDemo:demo,trackFirst:!old))
        }else{
            let root=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("LightStudio/TrackSongs/Projects",isDirectory:true)
            let style:StyleDemo? = project=="demo-hiphop" ? .hipHop : project=="demo-rock" ? .rock : nil
            _studio=StateObject(wrappedValue:Studio(folder:root.appendingPathComponent(project,isDirectory:true),trackFirst:true,styleDemo:style))
        }
    }
    var body:some View{
        Group{
            if legacy{
                Console(studio:studio,initialPage:.clips,projectAction:{studio.suspend();switchProject("main")},projectLabel:"Return to track studio")
            }else{
                TrackDesk(studio:studio,projectName:name,projects:projects,currentProject:project,switchProject:switchProject,newProject:newProject)
            }
        }.task{await studio.open()}
            .onChange(of:phase){next in
                if next == .active{studio.midiActive=true}
                if next == .background{studio.suspend()}
            }
    }
}
