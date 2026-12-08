import Foundation
import RigClient
import RigModel

extension MadeUpRows {
    /// OPENRIG_DEBUG_ROW=<file>, read once at launch: rows to show that nobody sent. RigStore adds them to the queue;
    /// ActionStore refuses every action on them. None in a release build.
    static let launch: MadeUpRows = {
        #if DEBUG
            MadeUpRows(
                json: ProcessInfo.processInfo.environment["OPENRIG_DEBUG_ROW"].flatMap {
                    FileManager.default.contents(atPath: $0)
                })
        #else
            MadeUpRows(json: nil)
        #endif
    }()

    /// OPENRIG_DEBUG_ASKS=<file>: made-up rows to the person, which AppStore adds to every rig's Needs You. Refused
    /// like `launch`: a Tell or a reply would reach the real seat the row names as its source.
    static let asks: MadeUpRows = {
        #if DEBUG
            MadeUpRows(
                json: ProcessInfo.processInfo.environment["OPENRIG_DEBUG_ASKS"].flatMap {
                    FileManager.default.contents(atPath: $0)
                })
        #else
            MadeUpRows(json: nil)
        #endif
    }()

    /// Whether `id` is a made-up row from either hook.
    static func isMadeUp(_ id: QItem.ID) -> Bool { launch.contains(id) || asks.contains(id) }
}
