import SwiftUI

struct ManagedAuthPanel: View {
    @ObservedObject var auth: ManagedAuthController
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            Text("Sign in to Assistant").font(.title2.bold())
            Button("Continue with Google") { auth.google() }.disabled(auth.isBusy)
            TextField("Email address",text:$auth.email).textContentType(.emailAddress).disabled(auth.isBusy)
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                Button(auth.resendWaitSeconds > 0 ? "Resend available in \(auth.resendWaitSeconds)s" : (auth.pendingEmail == nil ? "Send email code" : "Resend email code")) {
                    auth.sendOTP()
                }.disabled(auth.isBusy || auth.resendWaitSeconds > 0 || auth.email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let email = auth.pendingEmail { Text("Enter the code sent to \(email).").font(.caption) }
            SecureField("Email code",text:$auth.code).textContentType(.oneTimeCode).disabled(auth.isBusy || auth.pendingEmail == nil)
            Button("Verify code") { auth.verifyOTP() }
                .disabled(auth.isBusy || auth.pendingEmail == nil || auth.code.range(of: #"^[0-9]{6,8}$"#, options: .regularExpression) == nil)
            Button("Restore saved sign-in") { auth.restore() }.disabled(auth.isBusy)
            Button("Clear saved sign-in / retry signout") { Task { await auth.logout() } }.disabled(auth.isBusy)
            Text("Credentials are kept in this app's project-scoped Keychain. The backend verifies your account; AI and billing remain in development mode.")
                .font(.caption).foregroundStyle(.secondary)
            if auth.isBusy { HStack { ProgressView().controlSize(.small); Button("Cancel sign-in") { Task { await auth.cancel() } } } }
            if let message=auth.message { Text(message).font(.caption).foregroundStyle(.secondary) }
        }
    }
}
