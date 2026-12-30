import SwiftUI

/// Typealias directly targeting the `SwiftUI.State<Value>` property wrapper struct,
/// allowing clean compilation on macOS Command Line Tools environments without Xcode's SwiftUIMacros plugin.
public typealias ViewState<Value> = SwiftUI.State<Value>
