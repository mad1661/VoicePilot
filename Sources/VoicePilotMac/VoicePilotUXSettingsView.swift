import SwiftUI
import VoicePilotCore

public struct VoicePilotUXSettingsView: View {
    @State private var reviewingMemory = false
    @State private var notes = [AgentMemoryNote]()
    @State private var confirmingReset = false
    @State private var customText = ""
    @State private var feedback = ""
    @ObservedObject var coordinator: VoicePilotCoordinator
    private let instructionsStore = CustomInstructionsStore()
    private let memoryStore = AgentMemoryStore()

    public init(coordinator: VoicePilotCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        Form {
            Section("Custom instructions (planner)") {
                TextEditor(text: $customText)
                    .frame(height: 120)
                Button("Save instructions") {
                    do { try instructionsStore.save(customText); feedback = "Saved" }
                    catch { feedback = "Couldn’t save instructions." }
                }
            }
            Section("Agent memory") {
                if !feedback.isEmpty { Text(feedback).foregroundStyle(.secondary) }
                Text("Say “Remember that I prefer Safari for race results.” Preferences and instructions are shared across voice profiles.")
                Button("Review saved preferences…") {
                    notes = memoryStore.load()
                    reviewingMemory = true
                }
                .sheet(isPresented: $reviewingMemory) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Saved preferences").font(.headline)
                        Text("Say “Remember that I prefer Safari for race results.” Relevant notes are included in local planning on this Mac.")
                        List(notes.reversed()) { note in Text(note.text) }
                        HStack {
                            Button("Reset memory", role: .destructive) { confirmingReset = true }
                                .disabled(notes.isEmpty)
                                .confirmationDialog("Remove all saved preferences?", isPresented: $confirmingReset) {
                                    Button("Remove all", role: .destructive) {
                                        do { try memoryStore.reset(); notes = [] }
                                        catch { coordinator.statusLine = "Couldn’t reset saved preferences." }
                                    }
                                }
                            Spacer()
                            Button("Done") { reviewingMemory = false }
                        }
                    }.padding().frame(width: 460, height: 340)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { customText = instructionsStore.load() }
    }
}