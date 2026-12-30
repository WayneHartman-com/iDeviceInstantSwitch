//
//  InstantSwitchApp.swift
//  InstantSwitch
//
//  Created by Wayne Hartman on 12/30/26.
//

import SwiftUI

@main
struct InstantSwitchApp: App {
    var body: some Scene {
        WindowGroup {
            #if DEBUG && targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-SampleSavedRemotes") {
                SampleSavedRemotes()
            } else {
                ContentView()
            }
            #else
            ContentView()
            #endif
        }
    }
}
