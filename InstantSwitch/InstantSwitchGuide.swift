import SwiftUI

/// Front view of the portable IDEV0020 with its faceplate in place.
/// Light patterns follow the iDevices setup guide, pp. 7, 10, 30–31.
struct RemoteDiagram: View {
    var body: some View {
        HStack(spacing: 8) {
            ZStack(alignment: .top) {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Gradient(colors: [.white, Color(white: 0.91)]))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(.gray.opacity(0.45)))
                    .frame(width: 88, height: 188)
                    .shadow(color: .black.opacity(0.12), radius: 4, y: 3)
                VStack(spacing: 0) {
                    Rectangle()
                        .fill(LinearGradient(colors: [Color(white: 0.9), .white], startPoint: .top, endPoint: .bottom))
                        .frame(height: 104)
                    HStack(spacing: 0) {
                        Rectangle()
                            .fill(.orange.opacity(0.35))
                            .overlay(Rectangle().strokeBorder(.orange, lineWidth: 1.5))
                        Rectangle()
                            .fill(Color(white: 0.96))
                            .overlay(alignment: .leading) { Rectangle().fill(.gray).frame(width: 1) }
                    }
                    .frame(height: 14)
                    .overlay(alignment: .top) { Rectangle().fill(.gray).frame(height: 1) }
                }
                .frame(width: 56)
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(.gray))
                .padding(.top, 36)
                Capsule()
                    .fill(.blue)
                    .frame(width: 18, height: 4)
                    .shadow(color: .blue, radius: 3)
                    .padding(.top, 138)
            }
            .frame(width: 136, alignment: .leading)
            .overlay {
                Path { line in
                    line.move(to: CGPoint(x: 44, y: 140))
                    line.addLine(to: CGPoint(x: 90, y: 60))
                    line.addLine(to: CGPoint(x: 136, y: 60))
                }
                .stroke(.blue, lineWidth: 1.5)
                Path { line in
                    line.move(to: CGPoint(x: 29, y: 147))
                    line.addLine(to: CGPoint(x: 29, y: 169))
                    line.addLine(to: CGPoint(x: 91, y: 169))
                    line.addLine(to: CGPoint(x: 117, y: 128))
                    line.addLine(to: CGPoint(x: 136, y: 128))
                }
                .stroke(.orange, lineWidth: 1.5)
                Circle().fill(.orange).frame(width: 7, height: 7).position(x: 29, y: 147)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text("Status light").frame(height: 68)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Pairing Reset")
                    Text("Left button").font(.footnote).foregroundStyle(.secondary)
                }
                .frame(height: 68)
            }
            .font(.subheadline.bold())
            .multilineTextAlignment(.leading)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        }
        .environment(\.layoutDirection, .leftToRight)
        .padding(.vertical, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Front of the portable remote. There are two small buttons below the rocker. Pairing Reset is the left button. The status light sits just above the gap between them.")
    }
}

struct InstantSwitchGuide: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    RemoteDiagram().frame(maxWidth: .infinity)
                    Text("New remote? Pull the battery tab on the back. The light flashes blue for up to 30 minutes.")
                } header: {
                    Text("Portable Instant Switch")
                }
                Section("If the light isn’t flashing blue") {
                    Label("Only reset the remote you’re adding. It will lose its current pairing.", systemImage: "exclamationmark.triangle")
                        .font(.subheadline)
                    instruction(1, "Press and hold the left button below the rocker for about 10 seconds.")
                    instruction(2, "Release it when the light is flashing red rapidly.")
                    instruction(3, "Once it flashes blue, tap Done and start scanning.")
                }
                Section("Pairing and setup") {
                    light(.blue, "Flashing blue", "Ready to pair. Start scanning.", flashing: true)
                    light(.blue, "Solid blue", "Pairing mode has ended. Check the result in the app.")
                    light(.green, "5 green flashes", "Setup or a software update finished.", flashing: true)
                }
                Section("When you press the rocker") {
                    light(.red, "5 quick red flashes", "Replace the CR2032 battery.", flashing: true)
                    light(.red, "Solid red for 5 seconds", "The remote lost its connection to the wall switch.")
                    light(.yellow, "Solid yellow for 2 seconds", "The battery is low.")
                }
                Section("Other lights") {
                    light(.white, "White flash", "The remote is starting up or waking up.", flashing: true)
                    light(.purple, "Flashing purple", "A software update is in progress. Wait for it to finish.", flashing: true)
                }
            }
            .navigationTitle("Remote light guide")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func instruction(_ number: Int, _ text: String) -> some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: "\(number).circle.fill").foregroundStyle(.tint)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(number). \(text)")
    }

    private func light(_ color: Color, _ title: String, _ detail: String, flashing: Bool = false) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: flashing ? "sun.max.fill" : "circle.fill")
                .foregroundStyle(color)
                .shadow(color: .black.opacity(color == .white ? 0.75 : 0), radius: 1)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }
}
