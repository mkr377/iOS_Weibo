import SwiftUI

struct SettingsView: View {
    @Environment(ThemeSettings.self) private var theme
    @Environment(WeiboAccountStore.self) private var accountStore
    @Environment(\.dismiss) private var dismiss

    @State private var showLoginSheet = false

    var body: some View {
        @Bindable var theme = theme
        Form {
            Section("账号管理") {
                if accountStore.accounts.isEmpty {
                    Text("尚未保存账号")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(accountStore.accounts) { account in
                        Button {
                            Task { await accountStore.switchAccount(to: account.uid) }
                        } label: {
                            HStack(spacing: 10) {
                                AvatarView(urlString: account.avatarUrl, size: 32)
                                VStack(alignment: .leading) {
                                    Text(account.screenName)
                                        .foregroundStyle(.primary)
                                    Text("UID: \(account.uid)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if account.uid == accountStore.activeUid {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(theme.accentColor)
                                }
                            }
                        }
                        .swipeActions {
                            Button(role: .destructive) {
                                Task { await accountStore.removeAccount(uid: account.uid) }
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                }

                Button {
                    showLoginSheet = true
                } label: {
                    Label("添加 / 重新登录微博账号", systemImage: "person.badge.plus")
                        .foregroundStyle(theme.accentColor)
                }
            }

            Section("外观与主题") {
                Picker("深色模式", selection: $theme.appearance) {
                    ForEach(AppearanceMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("主题颜色")
                        .font(.subheadline)
                    let cols = [GridItem(.adaptive(minimum: 34), spacing: 10)]
                    LazyVGrid(columns: cols, spacing: 10) {
                        ForEach(ThemeSwatch.all) { swatch in
                            Circle()
                                .fill(swatch.color)
                                .frame(width: 30, height: 30)
                                .overlay {
                                    if theme.selectedSwatchId == swatch.id {
                                        Image(systemName: "checkmark")
                                            .font(.caption.bold())
                                            .foregroundStyle(.white)
                                    }
                                }
                                .onTapGesture {
                                    theme.selectedSwatchId = swatch.id
                                }
                        }
                    }
                }
                .padding(.vertical, 4)
            }

            Section("阅读与播放") {
                VStack(alignment: .leading) {
                    HStack {
                        Text("正文字号")
                        Spacer()
                        Text("\(theme.bodyFontSize, specifier: "%.1f") pt")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Slider(value: $theme.bodyFontSize, in: 13...20, step: 0.5)
                }

                VStack(alignment: .leading) {
                    HStack {
                        Text("正文行距")
                        Spacer()
                        Text("\(theme.bodyLineSpacing, specifier: "%.1f")")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Slider(value: $theme.bodyLineSpacing, in: 2...8, step: 0.5)
                }

                Toggle("自动隐藏底栏", isOn: $theme.autoHideTabBar)
                Toggle("显示评论点赞数", isOn: $theme.showCommentLikes)
                Toggle("后台播放声音", isOn: $theme.backgroundAudio)
            }

            Section("关于") {
                HStack {
                    Text("版本")
                    Spacer()
                    Text("1.0.0 (iOS)")
                        .foregroundStyle(.secondary)
                }
                Text("非官方微博客户端（SwiftUI iOS 17+ 移植版），登录 Cookie 仅保存在本机 Keychain。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("完成") { dismiss() }
            }
        }
        .sheet(isPresented: $showLoginSheet) {
            AccountLoginView()
        }
    }
}
