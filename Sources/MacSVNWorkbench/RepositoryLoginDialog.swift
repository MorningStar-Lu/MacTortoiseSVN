import AppKit
import CoreTypes
import FinderSyncBridge
import SVNCore

@MainActor
struct RepositoryLoginDialog {
    let language: MacSVNLanguage

    private var chinese: Bool { language == .simplifiedChinese }
    private var cancel: String { chinese ? "取消" : "Cancel" }

    func connect(to url: String) async throws -> Int64 {
        guard let address = URLComponents(string: url), address.scheme == "https",
              let host = address.host, !host.isEmpty else {
            throw SVNLoginError.unsupportedAddress
        }
        let endpoint = host + (address.port.map { ":\($0)" } ?? "")
        let alert = NSAlert()
        alert.messageText = chinese ? "连接到 \(endpoint)" : "Connect to \(endpoint)"
        alert.informativeText = chinese
            ? "读取仓库最新版本。留空使用 SVN 已保存的账号，macOS 可能会请求访问钥匙串。"
            : "Read the latest revision. Leave the username blank to use the saved SVN account. macOS may request Keychain access."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.placeholderString = chinese ? "SVN 用户名（可选）" : "SVN username (optional)"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: chinese ? "连接" : "Connect")
        alert.addButton(withTitle: cancel)
        guard alert.runModal() == .alertFirstButtonReturn else { throw CancellationError() }
        let username = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return try await SVNRepositoryLogin.connect(to: url, username: username) { question in
            answer(question, endpoint: endpoint)
        }
    }

    private func answer(_ question: SVNLoginPrompt, endpoint: String) -> SVNLoginReply? {
        let alert = NSAlert()
        let field: NSTextField
        switch question {
        case let .certificate(details):
            alert.alertStyle = .warning
            alert.messageText = chinese ? "核对 \(endpoint) 的证书" : "Verify the certificate for \(endpoint)"
            let instructions = chinese
                ? "请通过可信渠道核对下面的指纹。仅在确认一致后，才为此服务器保存这张证书。"
                : "Compare the fingerprint with a trusted source. Save this certificate for this server only if it matches."
            alert.informativeText = instructions + "\n\n" + details
            alert.addButton(withTitle: cancel)
            alert.addButton(withTitle: chinese ? "已核对，保存证书" : "Save Verified Certificate")
            return alert.runModal() == .alertSecondButtonReturn ? .verifiedCertificate : nil
        case .username:
            alert.messageText = chinese ? "登录 \(endpoint)" : "Sign in to \(endpoint)"
            field = NSTextField()
            field.placeholderString = chinese ? "SVN 用户名" : "SVN username"
        case let .password(username):
            alert.messageText = chinese ? "登录 \(endpoint)" : "Sign in to \(endpoint)"
            alert.informativeText = chinese ? "SVN 账号为 \(username)" : "SVN account \(username)"
            field = NSSecureTextField()
            field.placeholderString = chinese ? "SVN 密码" : "SVN password"
        }
        field.frame = NSRect(x: 0, y: 0, width: 320, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: chinese ? "登录" : "Sign In")
        alert.addButton(withTitle: cancel)
        defer { field.stringValue = "" }
        return alert.runModal() == .alertFirstButtonReturn ? .input(field.stringValue) : nil
    }

    func showSuccess(revision: Int64) {
        let alert = NSAlert()
        alert.messageText = chinese ? "仓库连接成功" : "Connected to Repository"
        alert.informativeText = chinese
            ? "远程版本为 r\(revision)。点击“更新工作副本”可同步本地文件。"
            : "The remote revision is r\(revision). Use Update Working Copy to sync local files."
        alert.runModal()
    }
}
