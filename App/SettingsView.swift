import SwiftUI
import EpsonConnectKit

struct SettingsView: View {
    @EnvironmentObject private var state: AppState

    @State private var password: String = ""
    @State private var showSecret = false

    var body: some View {
        NavigationView {
            Form {
                Section {
                    TextField("Client ID", text: $state.clientID)
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)

                    HStack {
                        if showSecret {
                            TextField("Client Secret", text: $state.clientSecret)
                                .textInputAutocapitalization(.never)
                                .disableAutocorrection(true)
                        } else {
                            SecureField("Client Secret", text: $state.clientSecret)
                        }
                        Button {
                            showSecret.toggle()
                        } label: {
                            Image(systemName: showSecret ? "eye.slash" : "eye")
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("应用凭据")
                } footer: {
                    Text("在 Epson Connect 开发者后台注册应用后获得。这两个值决定你能调哪些接口，别写死在公开仓库里。")
                        .font(.caption2)
                }

                Section {
                    TextField("Epson 账号邮箱", text: $state.email)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)

                    SecureField("密码", text: $password)

                    Button {
                        Task { await state.signIn(password: password) }
                    } label: {
                        HStack {
                            Text(state.signedIn ? "重新登录" : "登录")
                            Spacer()
                            if state.isBusy { ProgressView() }
                        }
                    }
                    .disabled(state.isBusy)

                    if state.signedIn {
                        Button(role: .destructive) {
                            state.signOut()
                        } label: {
                            Text("退出登录")
                        }
                    }
                } header: {
                    Text("账号")
                } footer: {
                    Text("密码只在登录请求里用一次，不落盘。拿到的是 OAuth2 令牌，存在 Keychain。")
                        .font(.caption2)
                }

                Section("状态") {
                    row("登录", state.signedIn ? "已登录" : "未登录")
                    row("设备数", "\(state.printers.count)")
                    if !state.phaseText.isEmpty {
                        row("当前", state.phaseText)
                    }
                    if let err = state.lastError {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }

                Section("说明") {
                    Text("""
                    这是 Epson Connect（云端打印）客户端，走 api.epsonconnect.com 的 REST 接口。
                    打印机必须先在 Epson 官网 / Epson Smart Panel 里注册到你的账号，并且在线。
                    局域网 ePOS 收据机不走这条路。
                    """)
                    .font(.caption)
                }
            }
            .navigationTitle("账号与凭据")
        }
        .navigationViewStyle(.stack)
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
    }
}
