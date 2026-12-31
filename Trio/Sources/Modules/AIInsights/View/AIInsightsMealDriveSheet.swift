import AuthenticationServices
import SwiftUI

extension AIInsights {
    /// Connects Google Drive and uploads the meals with their photos and videos.
    struct MealDriveSheet: View {
        @Environment(\.dismiss) private var dismiss
        @Environment(\.webAuthenticationSession) private var webAuthenticationSession
        @State private var uploader = MealDriveUploader.shared
        @State private var isConnecting = false
        @State private var showsInfo = false

        var body: some View {
            NavigationStack {
                Form {
                    if let account = uploader.account {
                        Section {
                            uploadButton
                            Toggle(
                                String(localized: "Upload automatically on Wi-Fi", comment: "FoodFinder Google Drive toggle"),
                                isOn: $uploader.isAutomatic
                            )
                            Toggle(
                                String(
                                    localized: "Include glucose and insulin",
                                    comment: "FoodFinder meal export include-therapy-data toggle"
                                ),
                                isOn: $uploader.includesTherapyData
                            )
                        }
                        Section {
                            Button(String(localized: "Disconnect", comment: "FoodFinder Google Drive disconnect button"), role: .destructive) {
                                Task { await uploader.disconnect() }
                            }
                            .disabled(uploader.progress != nil)
                        } header: {
                            Text(verbatim: account).textCase(nil)
                        }
                    } else {
                        Button(String(localized: "Connect Google Drive", comment: "FoodFinder Google Drive connect button")) {
                            Task { await connect() }
                        }
                        .disabled(isConnecting)
                    }
                    if let errorMessage = uploader.errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
                .navigationTitle(Text(verbatim: "Google Drive"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            showsInfo = true
                        } label: {
                            Image(systemName: "info.circle")
                        }
                        .accessibilityLabel(String(localized: "About this upload", comment: "FoodFinder Google Drive info button"))
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(String(localized: "Done", comment: "Close the FoodFinder Google Drive sheet")) {
                            dismiss()
                        }
                    }
                }
                .alert(Text(verbatim: "Google Drive"), isPresented: $showsInfo) {
                    Button(String(localized: "OK", comment: "Close the FoodFinder Google Drive info")) {}
                } message: {
                    Text(
                        "Your meals, photos and videos go to a folder in your own Google Drive. Everyone you share that folder with can read them. Trio only has access to the files it put there.",
                        comment: "FoodFinder Google Drive info"
                    )
                }
            }
        }

        private var uploadButton: some View {
            Button {
                Task { await uploader.upload(automatic: false) }
            } label: {
                HStack {
                    Text("Upload now", comment: "FoodFinder Google Drive upload button")
                    Spacer()
                    if let progress = uploader.progress {
                        if progress.total > 0 {
                            Text(verbatim: "\(progress.done)/\(progress.total)")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        ProgressView()
                    } else if let lastUpload = uploader.lastUpload {
                        Text(lastUpload, format: .relative(presentation: .named))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .disabled(uploader.progress != nil)
        }

        private func connect() async {
            isConnecting = true
            defer { isConnecting = false }
            uploader.errorMessage = nil
            do {
                let request = try uploader.signInRequest()
                let callback = try await webAuthenticationSession.authenticate(
                    using: request.url,
                    callbackURLScheme: request.clientID.callbackScheme
                )
                try await uploader.connect(request, callback: callback)
            } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
                return
            } catch {
                uploader.errorMessage = MealDriveUploader.message(for: error)
                return
            }
            await uploader.upload(automatic: true)
        }
    }
}
