import SwiftUI
import UIKit

private struct GreetingTemplate: Identifiable, Hashable {
    let id: String
    let title: String
    let subtitle: String
    let tag: String
}

struct GreetingEditorSheet: View {
    @ObservedObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    private static let templates: [GreetingTemplate] = [
        GreetingTemplate(
            id: "classic-2026",
            title: "Merry Christmas",
            subtitle: "2026",
            tag: "经典节日"
        ),
        GreetingTemplate(
            id: "warm-zh",
            title: "圣诞快乐",
            subtitle: "岁岁平安",
            tag: "中文祝福"
        ),
        GreetingTemplate(
            id: "silent-night",
            title: "Silent Night",
            subtitle: "Warm Wishes",
            tag: "静谧冬夜"
        ),
        GreetingTemplate(
            id: "starry-zh",
            title: "星河长明",
            subtitle: "圣诞喜乐",
            tag: "星夜诗意"
        )
    ]

    private var themeAccentColor: Color {
        let rgba = appState.theme.greetingAccentRGBA
        return Color(red: rgba.r, green: rgba.g, blue: rgba.b, opacity: rgba.a)
    }

    var body: some View {
        NavigationStack {
            Form {
                previewSection
                contentSection
                templatesSection
            }
            .scrollContentBackground(.hidden)
            .background(Color(red: 0.04, green: 0.05, blue: 0.07))
            .navigationTitle("3D 祝福牌设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .foregroundStyle(themeAccentColor)
                }
            }
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
        .presentationBackground(.ultraThinMaterial)
    }

    private var previewSection: some View {
        Section {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(themeAccentColor)
                    .frame(width: 4, height: 42)

                VStack(alignment: .leading, spacing: 3) {
                    let previewTitle = appState.greetingTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    Text(previewTitle.isEmpty ? "Merry Christmas" : previewTitle)
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                        .foregroundStyle(.white.opacity(appState.greetingEnabled ? 0.96 : 0.42))
                        .lineLimit(1)

                    let previewSubtitle = appState.greetingSubtitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !previewSubtitle.isEmpty {
                        Text(previewSubtitle)
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(themeAccentColor.opacity(appState.greetingEnabled ? 0.95 : 0.40))
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                Text(appState.greetingEnabled ? "已开启" : "已隐藏")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(appState.greetingEnabled ? .black : .white.opacity(0.65))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        Capsule()
                            .fill(appState.greetingEnabled ? themeAccentColor : Color.white.opacity(0.12))
                    )
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.black.opacity(0.72))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(themeAccentColor.opacity(appState.greetingEnabled ? 0.55 : 0.18), lineWidth: 1)
                    )
            )
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
        }
    }

    private var contentSection: some View {
        Section("祝福内容") {
            Toggle("显示悬浮 3D 祝福牌", isOn: $appState.greetingEnabled)
                .tint(themeAccentColor)

            VStack(alignment: .leading, spacing: 6) {
                Text("主标题")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField("Merry Christmas", text: $appState.greetingTitle)
                    .font(.system(size: 15, weight: .semibold))
                    .textInputAutocapitalization(.words)
                    .submitLabel(.done)
            }
            .padding(.vertical, 2)

            VStack(alignment: .leading, spacing: 6) {
                Text("副标题 / 署名")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField("2026", text: $appState.greetingSubtitle)
                    .font(.system(size: 14, weight: .medium))
                    .submitLabel(.done)
            }
            .padding(.vertical, 2)
        }
    }

    private var templatesSection: some View {
        Section("一键精选模板") {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(Self.templates) { template in
                    let isSelected = appState.greetingTitle == template.title
                        && appState.greetingSubtitle == template.subtitle

                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        appState.applyGreetingTemplate(title: template.title, subtitle: template.subtitle)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(template.tag)
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(isSelected ? themeAccentColor : .white.opacity(0.55))
                                Spacer()
                                if isSelected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundStyle(themeAccentColor)
                                }
                            }

                            Text(template.title)
                                .font(.system(size: 14, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)

                            Text(template.subtitle)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(themeAccentColor.opacity(0.9))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(11)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(isSelected ? themeAccentColor.opacity(0.16) : Color.white.opacity(0.06))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(
                                            isSelected ? themeAccentColor.opacity(0.75) : Color.white.opacity(0.14),
                                            lineWidth: isSelected ? 1.2 : 0.8
                                        )
                                )
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
        }
    }
}
