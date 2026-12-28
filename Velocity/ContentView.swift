// ContentView.swift — web shell host, edge-to-edge (no black bars).
import SwiftUI

struct ContentView: View {
    var body: some View {
        WebShellView().ignoresSafeArea()
    }
}
