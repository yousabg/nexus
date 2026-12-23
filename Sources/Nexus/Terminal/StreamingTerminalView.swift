import Foundation
import SwiftTerm

/// A terminal view that also hands on the raw process output.
final class StreamingTerminalView: LocalProcessTerminalView {
    /// Called with every chunk of process output, in addition to rendering it.
    var onProcessData: ((ArraySlice<UInt8>) -> Void)?

    override func dataReceived(slice: ArraySlice<UInt8>) {
        super.dataReceived(slice: slice)
        onProcessData?(slice)
    }
}
