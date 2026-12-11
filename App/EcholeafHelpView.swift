import SwiftUI
import UIKit

enum EcholeafHelpContent {
    static let title = "How to Use Echoleaf"

    enum Platform: String {
        case iOS, iPadOS, macOS

        var tags: Set<String> {
            [rawValue, "apple", self == .macOS ? "computer" : "touch"]
        }
    }

    enum Block: Equatable {
        case heading(level: Int, text: String)
        case paragraph(String)
        case bullet(String)
    }

    // EcholeafHelp.md is the verbatim Page text section of the shared brief 40
    // help.md. Both clients can use that same section and apply their own tags.
    static let source = Bundle.main.url(forResource: "EcholeafHelp", withExtension: "md")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }

    static func blocks(from source: String, for platform: Platform) -> [Block] {
        var result: [Block] = []
        // Keep headings pending until they have something visible beneath them.
        var pendingHeadings: [(level: Int, text: String)] = []
        var hiddenSectionLevel: Int?
        for rawLine in source.split(whereSeparator: \.isNewline) {
            let end = rawLine.range(of: "<!--")?.lowerBound ?? rawLine.endIndex
            var line = rawLine[..<end].trimmingCharacters(in: .whitespaces)[...]
            var tags = removeTags(from: &line)
            let level = line.prefix(while: { $0 == "#" }).count
            if level > 0 {
                line = line.dropFirst(level).drop(while: { $0.isWhitespace })
                tags += removeTags(from: &line)
            }
            let visible = tags.isEmpty || !platform.tags.isDisjoint(with: tags)
            guard !line.isEmpty else { continue }

            if level > 0 {
                if let hiddenSectionLevel, level > hiddenSectionLevel { continue }
                pendingHeadings.removeAll { $0.level >= level }
                hiddenSectionLevel = visible ? nil : level
                if visible { pendingHeadings.append((level, String(line))) }
                continue
            }
            guard hiddenSectionLevel == nil, visible else { continue }
            result.append(contentsOf: pendingHeadings.map { .heading(level: $0.level, text: $0.text) })
            pendingHeadings.removeAll()
            if line.hasPrefix("- ") {
                result.append(.bullet(String(line.dropFirst(2))))
            } else {
                result.append(.paragraph(String(line)))
            }
        }
        return result
    }

    private static func removeTags(from line: inout Substring) -> [String] {
        var tags: [String] = []
        while line.first == "[", let end = line.firstIndex(of: "]") {
            tags.append(String(line[line.index(after: line.startIndex)..<end]))
            line = line[line.index(after: end)...].drop(while: { $0.isWhitespace })
        }
        return tags
    }
}

struct EcholeafHelpView: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    private static let blocks: [EcholeafHelpContent.Block] = {
        #if targetEnvironment(macCatalyst)
        let platform = EcholeafHelpContent.Platform.macOS
        #else
        let platform: EcholeafHelpContent.Platform = UIDevice.current.userInterfaceIdiom == .pad ? .iPadOS : .iOS
        #endif
        return EcholeafHelpContent.blocks(from: EcholeafHelpContent.source ?? "", for: platform)
    }()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    // The navigation title displays the level-one heading.
                    ForEach(Array(Self.blocks.dropFirst().enumerated()), id: \.offset) { _, block in
                        content(for: block)
                    }
                }
                .frame(maxWidth: 630, alignment: .leading)
                .padding(24)
                .frame(maxWidth: .infinity)
            }
            .foregroundStyle(theme.primary)
            .background(theme.canvas.ignoresSafeArea())
            .navigationTitle(EcholeafHelpContent.title)
            .navigationBarTitleDisplayMode(.inline)
            .appNavigationBar(theme)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .frame(idealWidth: 680, idealHeight: 600)
        .appPresentationSurface(theme)
    }

    @ViewBuilder
    private func content(for block: EcholeafHelpContent.Block) -> some View {
        switch block {
        case let .heading(level, text):
            Text(verbatim: text)
                .font(level == 2 ? .title2.bold() : .headline)
                .padding(.top, 8)
                .accessibilityAddTraits(.isHeader)
        case let .paragraph(text):
            Text(verbatim: text)
        case let .bullet(text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("•").accessibilityHidden(true)
                Text(verbatim: text)
            }
            .padding(.leading, 8)
        }
    }
}
