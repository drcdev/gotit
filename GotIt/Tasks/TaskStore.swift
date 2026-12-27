import Foundation
import SwiftData
import SwiftUI

/// Where the task list is kept.
struct TaskStore {
    let container: ModelContainer
    /// Why the list will not outlast this run of the app, when it will not.
    let problem: String?

    /// Opens the task list on this device.
    ///
    /// Transcription matters more than the list, so if the saved list cannot be opened the app carries
    /// on with one held in memory, and says so, rather than not starting at all.
    static func open(inMemoryOnly: Bool = false) -> TaskStore {
        let schema = Schema([TaskItem.self, ExtractionProgress.self])
        var problem: String?
        if !inMemoryOnly {
            do {
                // A file of its own, apart from the default store an earlier build made for a placeholder.
                let saved = ModelConfiguration("Tasks", schema: schema)
                return TaskStore(container: try ModelContainer(for: schema, configurations: saved), problem: nil)
            } catch {
                problem = error.localizedDescription
            }
        }
        do {
            let memory = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
            return TaskStore(container: try ModelContainer(for: schema, configurations: memory), problem: problem)
        } catch {
            fatalError("The task list could not be created even in memory: \(error)")
        }
    }
}

extension EnvironmentValues {
    /// Why the task list is not being saved, when it is not.
    @Entry var taskStoreProblem: String?
}
