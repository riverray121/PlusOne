import SwiftUI

// Settings rows picked on scroll wheels. Collapsed, a row shows its value;
// tapping it opens the wheels inline beneath, tapping again closes them. The
// bound value is clamped to `range` on every wheel change, so callers always
// read a valid value. `onCommit` runs when the wheels close or the row leaves
// the screen open, for callers that act once per edit instead of per tick.

// Minutes as days, hours and minutes wheels. Days appear with `showsDays`;
// a range under an hour shows the minutes wheel alone.
struct DurationRow: View {
    let title: String
    @Binding var minutes: Int
    let range: ClosedRange<Int>
    var showsDays = false
    var zeroLabel: String? = nil
    var onCommit: () -> Void = {}

    var body: some View {
        WheelRow(title: title, value: valueLabel, onCommit: onCommit) {
            if showsDays {
                wheel(component(\.days), values: 0...(range.upperBound / (24 * 60)), unit: "d")
            }
            if range.upperBound >= 60 {
                wheel(component(\.hours), values: 0...hourLimit, unit: "h")
            }
            wheel(component(\.minutes), values: 0...min(59, range.upperBound), unit: "m")
        }
        .onChange(of: range) { _ in
            let clamped = clamp(minutes)
            if clamped != minutes { minutes = clamped }
        }
    }

    private var valueLabel: String {
        if minutes == 0, let zeroLabel { return zeroLabel }
        return durationLabel(minutes)
    }

    // Without a days wheel the hours wheel carries the whole range.
    private var hourLimit: Int {
        showsDays ? 23 : range.upperBound / 60
    }

    private struct Parts {
        var days: Int
        var hours: Int
        var minutes: Int
    }

    private var parts: Parts {
        if showsDays {
            return Parts(days: minutes / (24 * 60), hours: minutes % (24 * 60) / 60, minutes: minutes % 60)
        }
        return Parts(days: 0, hours: minutes / 60, minutes: minutes % 60)
    }

    private func component(_ path: WritableKeyPath<Parts, Int>) -> Binding<Int> {
        Binding(
            get: { parts[keyPath: path] },
            set: { newValue in
                var updated = parts
                updated[keyPath: path] = newValue
                minutes = clamp(updated.days * 24 * 60 + updated.hours * 60 + updated.minutes)
            }
        )
    }

    private func clamp(_ n: Int) -> Int {
        min(max(n, range.lowerBound), range.upperBound)
    }
}

// A plain count on one wheel.
struct CountRow: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    let unit: String
    var zeroLabel: String? = nil

    var body: some View {
        WheelRow(title: title, value: value == 0 ? (zeroLabel ?? "0 \(unit)") : "\(value) \(unit)") {
            wheel($value, values: range, unit: unit)
        }
    }
}

private struct WheelRow<Wheels: View>: View {
    let title: String
    let value: String
    var onCommit: () -> Void = {}
    @ViewBuilder let wheels: () -> Wheels

    @State private var expanded = false

    var body: some View {
        VStack(spacing: 0) {
            Button {
                withAnimation { expanded.toggle() }
                if !expanded { onCommit() }
            } label: {
                HStack {
                    Text(title)
                        .foregroundStyle(.primary)
                    Spacer()
                    Text(value)
                        .foregroundStyle(expanded ? Color.accentColor : .secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                HStack(spacing: 0) {
                    wheels()
                }
                .frame(height: 160)
            }
        }
        .onDisappear {
            if expanded { onCommit() }
        }
    }
}

// One wheel with its unit beside it. Each wheel is clipped to its own frame:
// side-by-side wheel pickers otherwise share an oversized touch area and the
// wrong wheel scrolls.
private func wheel(_ selection: Binding<Int>, values: ClosedRange<Int>, unit: String) -> some View {
    HStack(spacing: 4) {
        Picker(unit, selection: selection) {
            ForEach(Array(values), id: \.self) { Text("\($0)").tag($0) }
        }
        .pickerStyle(.wheel)
        .labelsHidden()
        Text(unit)
            .foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity)
    .clipped()
    .contentShape(Rectangle())
}
