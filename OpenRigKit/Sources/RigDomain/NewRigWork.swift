import Foundation

/// What closing New Rig would throw away, read from the sheet's own state so it can't drift from it.
public enum NewRigWork {
    /// True when the person chose a folder, typed a name the folder doesn't suggest, or changed a seat, on the
    /// shown draft or the one set aside by Template | Blank Rig. `startFolder` is the folder the sheet opened with.
    public static func wouldLose(
        folder: String?, startFolder: String?, name: String, draft: RigDraft?, setAside: RigDraft? = nil
    ) -> Bool {
        if folder != startFolder { return true }
        let suggested = folder.map { RigName.suggested(URL(filePath: $0).lastPathComponent) } ?? ""
        return name != suggested || draft?.hasSeatEdits == true || setAside?.hasSeatEdits == true
    }
}
