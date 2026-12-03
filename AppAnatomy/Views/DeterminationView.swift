import SwiftUI

/// How an absence looks, decided once.
///
/// Every pane that has to say "there is no answer here" draws it through this, so the words come
/// from the domain rather than from whichever view was written last. The rule this enforces is
/// the one that was already broken before it existed: the privacy pane said "Not Monitored Here"
/// while the privacy model said "Not Monitored", because two files each wrote their own string.
///
/// Three things are shown, and only when they are true: what kind of absence it is, why, and —
/// where the reader can actually act — the action. An absence with no remedy gets no button,
/// because a button that cannot help is worse than none.
struct AbsenceLabel: View {
    let absence: Absence
    /// Where the interface can send somebody, when the answer lives in another inspector.
    var navigate: ((InspectionDestination) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: absence.reason.symbol).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(absence.label).font(.title3.bold())
            }
            Text(absence.explanation)
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let destination = absence.destination, let navigate {
                Button(destination.invitation) { navigate(destination) }
                    .buttonStyle(.link).font(.caption)
            }
            if let remediation = absence.remediation {
                VStack(alignment: .leading, spacing: 2) {
                    Text(remediation.detail)
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let url = remediation.settingsURL {
                        Link(remediation.title, destination: url).font(.caption)
                    }
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// One field that either has an answer or explains why it has none.
///
/// The known side shows the value and the confidence it was derived with; the absent side shows
/// the absence. What it will not do is print a zero for something nobody measured.
struct DeterminationField<Value: Sendable>: View {
    let title: String
    let determination: Determination<Value>
    /// How the value reads. Passed in because formatting is the caller's business — bytes,
    /// counts and dates are not the same thing — while the *structure* is not.
    let format: (Value) -> String
    var navigate: ((InspectionDestination) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            switch determination {
            case let .known(value, confidence):
                Text(format(value)).font(.title3.bold()).monospacedDigit()
                Text(confidence.level.rawValue).font(.caption).foregroundStyle(.secondary)
            case let .absent(absence):
                AbsenceLabel(absence: absence, navigate: navigate)
            }
        }
    }
}
