import AppKit
import CairnCore
import SwiftUI

/// One notice: icon, what happened, and what it means.
private struct NoticeRow: View {
    let notice: Notice

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: notice.level == .warning ? "exclamationmark.triangle.fill" : "info.circle")
                .foregroundStyle(notice.level == .warning ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            VStack(alignment: .leading, spacing: 3) {
                Text(notice.title).font(.callout.weight(.semibold))
                Text(notice.detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Problems, spelled out at the top of the Home page.
struct AttentionCards: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let warnings = model.notices.filter { $0.level == .warning }
        if !warnings.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(warnings) { NoticeRow(notice: $0) }
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.orange.opacity(0.1)))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.orange.opacity(0.35)))
        }
    }
}

/// Things that are normal but worth knowing: one quiet line each on the Home page.
struct NotesRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let notes = model.notices.filter { $0.level == .note }
        if let first = notes.first {
            Button { model.showingNotices = true } label: {
                Label {
                    Text(first.title + (notes.count > 1 ? ", and \(notes.count - 1) more" : "") + ". ")
                        + Text("Why?").foregroundColor(.accentColor)
                } icon: { Image(systemName: "info.circle") }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(first.detail)
        }
    }
}

/// Every notice in full, from the status bar.
struct NoticesPopover: View {
    let notices: [Notice]
    /// The scanners' own words, for a bug report.
    let raw: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(notices) { NoticeRow(notice: $0) }
            if !raw.isEmpty {
                Divider()
                Button("Copy Technical Details") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(raw.joined(separator: "\n"), forType: .string)
                }
                .controlSize(.small)
            }
        }
        .padding(16)
        .frame(width: 420)
    }
}
