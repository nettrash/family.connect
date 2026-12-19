//
//  MacCallWindow.swift
//  FamilyConnect
//
//  What the Call window holds: the call, or — with no call behind it —
//  nothing, and the window closes itself.
//
//  The window is the call manager's to open and close (RootView). One with
//  no call behind it used to draw a call with no name, no status, and Mute
//  and Hang Up buttons that did nothing (#213). The Window menu offered it
//  to anybody (FamilyConnectApp now removes that item), and a window
//  restored at launch can still come back without a call.
//

#if os(macOS)

import SwiftUI

struct MacCallWindow: View {
    @Environment(CallManager.self) private var calls
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        Group {
            if calls.isIdle {
                // Never a frame of a call that isn't there.
                Color.clear
            } else {
                CallView()
            }
        }
        // Video needs room; a voice call just centers in it. The window is
        // resizable down to the minimum this sets — .contentSize would pin
        // it at the default forever.
        .frame(minWidth: 480, minHeight: 400)
        .onAppear {
            if calls.isIdle { dismissWindow(id: MacWindow.call) }
        }
    }
}

#endif
