import SwiftUI
import CoreAudioKit
import AVFoundation

struct PluginDesk: View {
    @ObservedObject var studio: Studio
    @Environment(\.dismiss) private var dismiss
    @State private var edit: Slot?
    @State private var destination = 3
    @State private var map = false
    var body: some View {
        NavigationStack {
            List {
                ForEach(Slot.allCases) { slot in
                    Section(slot.rawValue) {
                        if let saved = studio.session.plugin(slot) {
                            HStack {
                                Text(saved.name); Spacer()
                                if studio.sound.chain.unit(slot) != nil {
                                    Button("Open") { edit = slot }.buttonStyle(.bordered)
                                } else { Text("Unavailable").font(.caption).foregroundStyle(Paint.coral) }
                            }
                            if slot == .instrument {
                                Picker("Map chromatic pads to",selection:$destination) {
                                    ForEach(0..<4,id:\.self) { Text("Bank " + bankLetters[$0]).tag($0) }
                                }
                                Button("Map C4–D♯5 to bank " + bankLetters[destination]) { map = true }
                            }
                        }
                        NavigationLink(studio.session.plugin(slot) == nil ? "Choose a plug-in" : "Change plug-in") {
                            PluginBrowser(studio:studio,slot:slot)
                        }
                        if studio.session.plugin(slot) != nil {
                            Button("Remove from slot",role:.destructive) { Task { await studio.choosePlugin(nil,slot:slot) } }
                        }
                    }
                }
            }.navigationTitle("Plug-ins").toolbar { Button("Done") { dismiss() } }
            .disabled(studio.busy || studio.recording)
            .overlay { if studio.busy { ProgressView() } }
            .sheet(item:$edit,onDismiss:{ studio.savePluginStates(); studio.flush() }) { slot in
                if let unit = studio.sound.chain.unit(slot) { PluginEditor(unit:unit) }
            }
            .confirmationDialog("Replace the pads in bank " + bankLetters[destination] + " with instrument notes?",isPresented:$map,titleVisibility:.visible) {
                Button("Map instrument") { studio.mapKeys(to:destination) }; Button("Cancel",role:.cancel) {}
            }
        }.tint(Paint.coral)
    }
}
private struct PluginBrowser: View {
    @ObservedObject var studio: Studio
    let slot: Slot
    @Environment(\.dismiss) private var dismiss
    @State private var choices: [PluginChoice] = []
    @State private var query = ""
    var body: some View {
        List {
            if choices.isEmpty { Text("Install a compatible audio unit, then refresh this list.").foregroundStyle(.secondary) }
            ForEach(choices.filter { query.isEmpty || ($0.name+" "+$0.manufacturer).localizedCaseInsensitiveContains(query) }) { item in
                Button {
                    Task {
                        await studio.choosePlugin(item,slot:slot)
                        if studio.session.plugin(slot)?.id == item.id { dismiss() }
                    }
                } label: {
                    VStack(alignment:.leading) { Text(item.name).foregroundStyle(.primary); Text(item.manufacturer).font(.caption).foregroundStyle(.secondary) }
                }
            }
        }
        .searchable(text:$query).navigationTitle(slot.rawValue)
        .task { choices = PluginChoice.list(slot) }.refreshable { choices = PluginChoice.list(slot) }
        .disabled(studio.busy)
        .alert("Plug-in",isPresented:Binding(get:{studio.message != nil},set:{if !$0 { studio.message = nil }})) {
            Button("OK") { studio.message = nil }
        } message: { Text(studio.message ?? "") }
    }
}
private struct PluginEditor: View {
    let unit: HostedUnit
    @Environment(\.dismiss) private var dismiss
    @State private var controller: UIViewController?
    @State private var loading = true
    @State private var revision = 0
    var body: some View {
        NavigationStack {
            Group {
                if let controller { PluginPanel(controller:controller) }
                else if loading { ProgressView() }
                else {
                    let params = unit.av.auAudioUnit.parameterTree?.allParameters.filter { $0.maxValue > $0.minValue && $0.flags.contains(.flag_IsWritable) } ?? []
                    List {
                        let presets = unit.av.auAudioUnit.factoryPresets ?? []
                        if !presets.isEmpty {
                            Menu("Factory preset") {
                                ForEach(presets,id:\.number) { preset in Button(preset.name) { unit.av.auAudioUnit.currentPreset = preset; revision += 1 } }
                            }
                        }
                        if params.isEmpty { Text("This plug-in exposes no editable parameters.").foregroundStyle(.secondary) }
                        ForEach(params,id:\.address) { p in ParameterControl(parameter:p) }.id(revision)
                    }
                }
            }.navigationTitle(unit.label).navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .task {
                controller = await withCheckedContinuation { continuation in
                    unit.av.auAudioUnit.requestViewController { vc in continuation.resume(returning:vc) }
                }
                loading = false
            }
        }
    }
}
private struct ParameterControl: View {
    let parameter: AUParameter
    @State private var value: Double
    init(parameter: AUParameter) { self.parameter = parameter; _value = State(initialValue:Double(parameter.value)) }
    var body: some View {
        ValueSlider(label:parameter.displayName,readout:String(format:"%.2f",value),
                    value:Binding(get:{value},set:{value = $0; parameter.value = Float($0)}),
                    range:Double(parameter.minValue)...Double(parameter.maxValue))
    }
}
