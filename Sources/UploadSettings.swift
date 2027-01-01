import SwiftUI

/// The sheet where uploads are set up. Keys go to the Keychain, nowhere else.
struct UploadSetup: View {
    var done: () -> Void
    @State private var destination = UploadAccount.destination ?? UploadDestination()
    @State private var accessID = ""
    @State private var secret = ""
    @State private var problem: String?
    @State private var isSaving = false
    private let isConfigured = UploadAccount.destination != nil

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Upload to your storage").font(.system(size: 17, weight: .semibold))
                Text("Works with Amazon S3, Cloudflare R2 and other S3-compatible storage. The link is copied after each upload.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 9) {
                row("Bucket", "my-snips", $destination.bucket)
                row("Region", "us-east-1", $destination.region)
                row("Endpoint", "Leave empty for Amazon S3", $destination.endpoint)
                row("Folder", "Optional", $destination.prefix)
                row("Link domain", "Optional, https://images.example.com", $destination.linkBase)
                GridRow {
                    Text("Access key").gridColumnAlignment(.trailing)
                    TextField("", text: $accessID, prompt: Text(isConfigured ? "Saved. Enter it again to change it." : "Key ID"))
                }
                GridRow {
                    Text("Secret key")
                    SecureField("", text: $secret, prompt: Text(isConfigured ? "Saved" : "Secret")).privacySensitive()
                }
            }
            .textFieldStyle(.roundedBorder).font(.system(size: 12.5))
            if let problem {
                Text(problem).font(.system(size: 12)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if isConfigured {
                    Button("Turn off uploads", role: .destructive) { store(nil) }.systemGlassButton()
                }
                Spacer()
                Button("Cancel", action: done).keyboardShortcut(.cancelAction).systemGlassButton()
                Button("Save", action: save).keyboardShortcut(.defaultAction).systemGlassProminent()
                    .disabled(destination.bucket.isEmpty || accessID.isEmpty || secret.isEmpty)
            }
            .controlSize(.large)
        }
        .padding(22).frame(width: 440)
        .disabled(isSaving)
    }

    private func row(_ name: String, _ prompt: String, _ value: Binding<String>) -> some View {
        GridRow {
            Text(name).gridColumnAlignment(.trailing)
            TextField("", text: value, prompt: Text(prompt)).autocorrectionDisabled().accessibilityLabel(name)
        }
    }

    private func save() {
        do {
            var clean = try destination.normalized()
            // Everyone but Amazon expects the bucket in the path.
            if !clean.endpoint.isEmpty { clean.pathStyle = true }
            let account = UploadCredentials(destination: clean, accessID: accessID, secret: secret, token: "")
            try account.validate()
            store(account)
        } catch { problem = error.localizedDescription }
    }

    private func store(_ account: UploadCredentials?) {
        isSaving = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { if let account { try UploadAccount.store(account) } else { try UploadAccount.forget() } }
            DispatchQueue.main.async {
                isSaving = false
                if case .failure(let error) = result { problem = error.localizedDescription } else { done() }
            }
        }
    }
}
