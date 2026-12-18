import Foundation
import SwiftUI

struct SuggestionItem: Identifiable {
    let id: String
    let icon: String
    let title: String
    let prompt: String
}

struct EmptyStateView: View {
    @Environment(AppModel.self) private var app
    var onOpenModelPicker: () -> Void
    var onSuggestion: (String) -> Void

    private static let suggestions: [SuggestionItem] = [
        SuggestionItem(
            id: "news",
            icon: "globe",
            title: "Research the latest AI news with sources",
            prompt: "What are the biggest AI announcements this week? Use web search and cite your sources."
        ),
        SuggestionItem(
            id: "compare",
            icon: "arrow.left.arrow.right",
            title: "Compare two products using recent reviews",
            prompt: "Compare the latest iPhone Pro and Galaxy Ultra cameras using recent reviews. Give me a short verdict with sources."
        ),
        SuggestionItem(
            id: "plan",
            icon: "map",
            title: "Plan a three-day trip to Kyoto",
            prompt: "Plan a three-day trip to Kyoto for someone who loves food and walking. Check current opening hours and seasonal tips."
        ),
        SuggestionItem(
            id: "explain",
            icon: "sparkles",
            title: "Explain how on-device AI works",
            prompt: "Explain how an on-device language model fits inside an iPhone's memory, in simple terms."
        )
    ]

    private var model: LocalModel { app.selectedModel }
    private var isDownloaded: Bool { app.modelManager.isDownloaded(model) }
    private var installedModels: [LocalModel] { app.allModels.filter { app.modelManager.isDownloaded($0) } }
    private var compatibility: ModelCompatibility { DeviceCapabilities.compatibility(for: model) }
    private var canChat: Bool { isDownloaded && compatibility.isSupported }

    private var failureMessage: String? {
        if case .failed(let message) = app.engine.loadState { return message }
        return nil
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 18) {
                    Spacer(minLength: 30)

                    BrandMark(size: 46)

                    Text("How can I help you today?")
                        .font(.system(size: 25, weight: .semibold))
                        .foregroundStyle(Theme.label)
                        .multilineTextAlignment(.center)

                    if canChat {
                        suggestionsView
                    } else {
                        setupCard
                    }

                    if let failureMessage {
                        errorCard(failureMessage)
                    }

                    Spacer(minLength: 16)

                    Text("Private and on-device")
                        .font(.caption)
                        .foregroundStyle(Theme.tertiaryLabel)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 18)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .top)
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    // MARK: Suggestions

    private var suggestionsView: some View {
        VStack(spacing: 8) {
            ForEach(Self.suggestions) { item in
                Button {
                    onSuggestion(item.prompt)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: item.icon)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(Theme.secondaryLabel)
                            .frame(width: 22)
                        Text(item.title)
                            .font(.system(size: 15))
                            .foregroundStyle(Theme.label)
                            .multilineTextAlignment(.leading)
                            .lineLimit(2)
                        Spacer(minLength: 4)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Theme.secondaryBackground)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(app.isBusy)
            }
        }
        .frame(maxWidth: 520)
    }

    // MARK: Setup

    private var setupCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 22, weight: .regular))
                    .foregroundStyle(Theme.accent)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 4) {
                    Text(setupTitle)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.label)
                    Text(setupMessage)
                        .font(.footnote)
                        .foregroundStyle(Theme.secondaryLabel)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Button {
                if installedModels.isEmpty || !compatibility.isSupported {
                    app.selectedTab = .models
                } else {
                    onOpenModelPicker()
                }
            } label: {
                Text(setupButtonTitle)
                    .font(.system(size: 15, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.accent)
            .disabled(app.isBusy)
        }
        .padding(16)
        .frame(maxWidth: 520, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Theme.secondaryBackground)
        )
    }

    private var setupTitle: String {
        if isDownloaded && !compatibility.isSupported {
            return "\(model.name) can't run on this device"
        }
        return "Set up a local model"
    }

    private var setupMessage: String {
        if isDownloaded && !compatibility.isSupported {
            return compatibility.message
        }
        if !isDownloaded && !compatibility.isSupported {
            return compatibility.message
        }
        return "Download a model once and it runs entirely on this device. You can switch models any time in the Models tab."
    }

    private var setupButtonTitle: String {
        if !compatibility.isSupported || installedModels.isEmpty {
            return "Choose a model"
        }
        return "Select installed model"
    }

    private func errorCard(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Theme.orange)
                    .padding(.top, 1)
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryLabel)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            Button("Try again") {
                Task { @MainActor in await app.loadSelectedModel() }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .tint(Theme.accent)
            .disabled(app.isBusy)
            .padding(.leading, 21)
        }
        .padding(12)
        .frame(maxWidth: 520, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Theme.orange.opacity(0.08))
        )
    }
}
