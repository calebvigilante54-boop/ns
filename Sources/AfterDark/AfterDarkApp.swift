import Security
import SwiftUI
import UIKit

@main
struct AfterDarkApp: App {
    var body: some Scene {
        WindowGroup {
            AppRootView()
        }
    }
}

private struct ModelOption: Identifiable, Hashable {
    let id: String
    let title: String

    static func fetch(from endpoint: String) async throws -> [ModelOption] {
        guard let url = URL(string: endpoint) else {
            throw AppError.message("The model catalog URL is invalid.")
        }
        let (data, response) = try await URLSession.shared.data(from: url)
        try validate(response)

        let json = try JSONSerialization.jsonObject(with: data)
        let records: [[String: Any]]
        if let array = json as? [[String: Any]] {
            records = array
        } else if let object = json as? [String: Any] {
            records = (object["data"] as? [[String: Any]])
                ?? (object["models"] as? [[String: Any]])
                ?? []
        } else {
            records = []
        }

        let options = records.compactMap { record -> ModelOption? in
            guard let id = (record["id"] as? String) ?? (record["name"] as? String),
                  !id.isEmpty else { return nil }
            let title = (record["title"] as? String)
                ?? (record["name"] as? String)
                ?? id
            return ModelOption(id: id, title: title)
        }
        guard !options.isEmpty else {
            throw AppError.message("No free models are currently listed by the provider.")
        }
        return options
    }
}

private struct ChatMessage: Identifiable {
    let id = UUID()
    let role: String
    let text: String
    var imageData: Data? = nil
}

private enum AppError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        }
    }
}

private func validate(_ response: URLResponse) throws {
    guard let http = response as? HTTPURLResponse else {
        throw AppError.message("The provider returned an invalid response.")
    }
    guard (200..<300).contains(http.statusCode) else {
        throw AppError.message(providerError(from: http))
    }
}

private func providerError(from response: HTTPURLResponse, body: Data? = nil) -> String {
    if let body,
       let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
       let error = object["error"] as? [String: Any] {
        if let description = error["message"] as? String { return description }
        if let description = error["error_description"] as? String { return description }
    }
    if let body,
       let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
       let description = object["error_description"] as? String {
        return description
    }
    return "Provider request failed (HTTP \(response.statusCode))."
}

private enum Keychain {
    private static let service = "com.calebvigilante54.afterdark"
    private static let account = "pollinations-access-token"

    static func read() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ token: String) throws {
        let data = Data(token.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var insert = query
            attributes.forEach { insert[$0.key] = $0.value }
            let addStatus = SecItemAdd(insert as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw AppError.message("Could not securely save the provider authorization.")
            }
        } else if status != errSecSuccess {
            throw AppError.message("Could not update the secure provider authorization.")
        }
    }

    static func delete() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

private struct OAuthMetadata: Decodable {
    let deviceAuthorizationEndpoint: URL
    let tokenEndpoint: URL

    enum CodingKeys: String, CodingKey {
        case deviceAuthorizationEndpoint = "device_authorization_endpoint"
        case tokenEndpoint = "token_endpoint"
    }
}

private struct DeviceAuthorization: Decodable {
    let deviceCode: String
    let userCode: String
    let verificationURI: URL
    let verificationURIComplete: URL?
    let expiresIn: Int
    let interval: Int

    enum CodingKeys: String, CodingKey {
        case deviceCode = "device_code"
        case userCode = "user_code"
        case verificationURI = "verification_uri"
        case verificationURIComplete = "verification_uri_complete"
        case expiresIn = "expires_in"
        case interval
    }
}

private struct OAuthToken: Decodable {
    let accessToken: String

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
    }
}

private enum PollinationsOAuth {
    private static let discoveryURL = URL(string: "https://enter.pollinations.ai/.well-known/oauth-authorization-server")!

    static func authorize(onCode: @escaping (DeviceAuthorization) -> Void) async throws -> String {
        let (metadataData, metadataResponse) = try await URLSession.shared.data(from: discoveryURL)
        try validate(metadataResponse)
        let metadata = try JSONDecoder().decode(OAuthMetadata.self, from: metadataData)

        let authorization = try await requestDeviceAuthorization(at: metadata.deviceAuthorizationEndpoint)
        await MainActor.run { onCode(authorization) }
        let approvalURL = authorization.verificationURIComplete ?? authorization.verificationURI
        await UIApplication.shared.open(approvalURL)

        var interval = max(authorization.interval, 5)
        let deadline = Date().addingTimeInterval(TimeInterval(authorization.expiresIn))
        while Date() < deadline {
            try await Task.sleep(nanoseconds: UInt64(interval) * 1_000_000_000)
            do {
                return try await pollToken(
                    at: metadata.tokenEndpoint,
                    deviceCode: authorization.deviceCode
                )
            } catch OAuthPollingError.pending {
                continue
            } catch OAuthPollingError.slowDown {
                interval += 5
            }
        }
        throw AppError.message("The approval code expired. Connect again to request a new one.")
    }

    private static func requestDeviceAuthorization(at endpoint: URL) async throws -> DeviceAuthorization {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = formBody([
            "scope": "generate",
            "models": "text,image",
            "budget": "1",
            "expiry": "7"
        ])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AppError.message("The provider returned an invalid authorization response.")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw AppError.message(providerError(from: http, body: data))
        }
        return try JSONDecoder().decode(DeviceAuthorization.self, from: data)
    }

    private static func pollToken(at endpoint: URL, deviceCode: String) async throws -> String {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = formBody([
            "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
            "device_code": deviceCode
        ])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AppError.message("The provider returned an invalid token response.")
        }
        if (200..<300).contains(http.statusCode) {
            return try JSONDecoder().decode(OAuthToken.self, from: data).accessToken
        }

        let error = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
        switch error {
        case "authorization_pending": throw OAuthPollingError.pending
        case "slow_down": throw OAuthPollingError.slowDown
        case "access_denied":
            throw AppError.message("Authorization was denied on the provider page.")
        case "expired_token":
            throw AppError.message("The approval code expired. Connect again to request a new one.")
        default:
            throw AppError.message(providerError(from: http, body: data))
        }
    }

    private static func formBody(_ values: [String: String]) -> Data {
        var components = URLComponents()
        components.queryItems = values.map { URLQueryItem(name: $0.key, value: $0.value) }
        return Data((components.percentEncodedQuery ?? "").utf8)
    }
}

private enum OAuthPollingError: Error {
    case pending
    case slowDown
}

private struct ChatCompletionRequest: Encodable {
    struct Message: Encodable {
        let role: String
        let content: String
    }
    let model: String
    let messages: [Message]
    let max_tokens = 600
}

private struct ChatCharacter: Identifiable, Hashable {
    let id: String
    let name: String
    let age: Int
    let pronouns: String
    let tagline: String
    let personality: String
    let appearance: String
    let symbol: String

    static let choices = [
        ChatCharacter(
            id: "mira",
            name: "Mira",
            age: 25,
            pronouns: "she/her",
            tagline: "A playful cyberpunk mechanic",
            personality: "clever, playful, resourceful, and fiercely loyal",
            appearance: "a fictional 25-year-old adult woman with a short dark bob, teal highlights, and a practical jacket",
            symbol: "gearshape.2.fill"
        ),
        ChatCharacter(
            id: "elias",
            name: "Elias",
            age: 28,
            pronouns: "he/him",
            tagline: "A warm-hearted fantasy bard",
            personality: "charming, thoughtful, romantic, and attentive",
            appearance: "a fictional 28-year-old adult man with wavy auburn hair, kind green eyes, and a travel-worn bard's coat",
            symbol: "music.note"
        ),
        ChatCharacter(
            id: "quinn",
            name: "Quinn",
            age: 27,
            pronouns: "they/them",
            tagline: "A witty paranormal detective",
            personality: "observant, curious, dry-humored, and quietly kind",
            appearance: "a fictional 27-year-old adult with short silver hair, hazel eyes, and a dark detective's coat",
            symbol: "sparkle.magnifyingglass"
        ),
        ChatCharacter(
            id: "sora",
            name: "Sora",
            age: 26,
            pronouns: "she/her",
            tagline: "A daring deep-space pilot",
            personality: "bold, curious, quick-witted, and adventurous",
            appearance: "a fictional 26-year-old adult woman with long black hair, amber eyes, and a sleek pilot jacket",
            symbol: "airplane"
        )
    ]
}

private struct AppRootView: View {
    @AppStorage("afterdark-adult-confirmed") private var adultConfirmed = false
    @AppStorage("afterdark-character-id") private var selectedCharacterID = ChatCharacter.choices[0].id
    @State private var token: String?
    @State private var messages: [ChatMessage] = []
    @State private var draft = ""
    @State private var textModels: [ModelOption] = []
    @State private var imageModels: [ModelOption] = []
    @State private var selectedTextModel = ""
    @State private var selectedImageModel = ""
    @State private var loadingModels = false
    @State private var isSending = false
    @State private var isGeneratingImage = false
    @State private var deviceCode: DeviceAuthorization?
    @State private var authTask: Task<Void, Never>?
    @State private var errorMessage: String?
    @State private var isCharacterPickerPresented = false
    @State private var isCharacterResetConfirmationPresented = false

    private var selectedCharacter: ChatCharacter {
        ChatCharacter.choices.first(where: { $0.id == selectedCharacterID }) ?? ChatCharacter.choices[0]
    }

    private var systemPrompt: String {
        """
        You are \(selectedCharacter.name), a fictional \(selectedCharacter.age)-year-old adult (\(selectedCharacter.pronouns)). Your character is \(selectedCharacter.personality). Stay in character while responding naturally.
        All characters are fictional, consenting adults aged 18 or older. Do not sexualize minors or non-consenting real people. Follow applicable provider safety policies, and refuse requests that violate them.
        """
    }

    var body: some View {
        Group {
            if adultConfirmed {
                chatScreen
            } else {
                ageGate
            }
        }
        .preferredColorScheme(.dark)
        .tint(Color.pink)
        .task {
            token = Keychain.read()
            await loadModels()
        }
        .alert("Unable to complete request", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "Unknown error")
        }
        .sheet(isPresented: $isCharacterPickerPresented) {
            CharacterPickerView(selectedCharacterID: selectedCharacter.id) { character in
                selectedCharacterID = character.id
            }
            .presentationDetents([.medium, .large])
        }
        .confirmationDialog(
            "Changing characters starts a fresh chat. Your current chat will be cleared.",
            isPresented: $isCharacterResetConfirmationPresented,
            titleVisibility: .visible
        ) {
            Button("Start fresh and choose a character", role: .destructive) {
                messages.removeAll()
                isCharacterPickerPresented = true
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var ageGate: some View {
        VStack(spacing: 24) {
            Image(systemName: "moon.stars.fill")
                .font(.system(size: 54))
                .foregroundStyle(.pink)
            Text("AfterDark")
                .font(.largeTitle.bold())
            Text("This app is intended for adults. Characters must be fictional, consenting adults. Provider safeguards and content policies still apply.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Text("Age confirmation is not identity verification.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button("I am 18 or older") {
                adultConfirmed = true
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
    }

    private var chatScreen: some View {
        VStack(spacing: 0) {
            header
            if token == nil {
                connectionPanel
            }
            modelControls
            Divider().overlay(Color.white.opacity(0.1))
            conversation
            composer
        }
        .background(Color(red: 0.055, green: 0.045, blue: 0.075).ignoresSafeArea())
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("AfterDark")
                        .font(.title2.bold())
                    Text(token == nil ? "Connect to start chatting" : "Fictional adult chat")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if token != nil {
                    Button {
                        Keychain.delete()
                        token = nil
                        messages.removeAll()
                    } label: {
                        Image(systemName: "rectangle.portrait.and.arrow.right")
                            .font(.title3)
                    }
                    .accessibilityLabel("Disconnect provider account")
                }
            }

            Button(action: requestCharacterChange) {
                HStack(spacing: 10) {
                    Image(systemName: selectedCharacter.symbol)
                        .font(.title3)
                        .foregroundStyle(.pink)
                        .frame(width: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(selectedCharacter.name) · \(selectedCharacter.age)")
                            .font(.subheadline.bold())
                        Text(selectedCharacter.tagline)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Label("Choose", systemImage: "chevron.down")
                        .font(.caption.bold())
                        .foregroundStyle(.pink)
                }
                .padding(10)
                .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Choose character. Current character: \(selectedCharacter.name)")
        }
        .padding()
    }

    private func requestCharacterChange() {
        if messages.isEmpty {
            isCharacterPickerPresented = true
        } else {
            isCharacterResetConfirmationPresented = true
        }
    }

    private var connectionPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Connect Pollinations")
                .font(.headline)
            Text("The app uses your provider-approved generation key. Approval defaults to a $1 budget and 7-day expiry; you can review or change both before approving.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            if let activeCode = deviceCode {
                HStack {
                    Text(activeCode.userCode)
                        .font(.system(.title3, design: .monospaced).bold())
                        .textSelection(.enabled)
                    Spacer()
                    Button("Open approval page") {
                        UIApplication.shared.open(
                            activeCode.verificationURIComplete ?? activeCode.verificationURI
                        )
                    }
                    .buttonStyle(.bordered)
                }
                Text("Enter this code on the provider page. Waiting for approval…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Cancel", role: .cancel) {
                    authTask?.cancel()
                    authTask = nil
                    deviceCode = nil
                }
                .font(.caption)
            } else {
                Button {
                    beginAuthorization()
                } label: {
                    if authTask != nil {
                        ProgressView().tint(.white)
                    } else {
                        Label("Connect account", systemImage: "link")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(authTask != nil)
            }
        }
        .padding()
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal)
        .padding(.bottom, 12)
    }

    private var modelControls: some View {
        HStack(spacing: 10) {
            modelPicker(title: "Chat model", models: textModels, selection: $selectedTextModel)
            modelPicker(title: "Image model", models: imageModels, selection: $selectedImageModel)
            Button {
                Task { await loadModels() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .disabled(loadingModels)
            .accessibilityLabel("Refresh free models")
        }
        .padding(.horizontal)
        .padding(.bottom, 12)
    }

    private func modelPicker(title: String, models: [ModelOption], selection: Binding<String>) -> some View {
        Menu {
            ForEach(models) { model in
                Button(model.title) { selection.wrappedValue = model.id }
            }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(models.first(where: { $0.id == selection.wrappedValue })?.title ?? (loadingModels ? "Loading…" : "Unavailable"))
                    .font(.caption)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(9)
            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
        }
        .disabled(models.isEmpty || loadingModels)
    }

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 14) {
                    if messages.isEmpty {
                        Text("Chat with \(selectedCharacter.name), or describe an image to create.")
                            .foregroundStyle(.secondary)
                            .padding(.top, 40)
                    }
                    ForEach(messages) { message in
                        MessageBubble(message: message)
                            .id(message.id)
                    }
                    if isSending || isGeneratingImage {
                        HStack {
                            ProgressView()
                            Text(isSending ? "Thinking…" : "Creating image…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                        .padding(.horizontal)
                    }
                }
                .padding(.vertical)
            }
            .onChange(of: messages.count) { _ in
                if let last = messages.last {
                    withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
        }
    }

    private var composer: some View {
        VStack(spacing: 8) {
            HStack(alignment: .bottom, spacing: 10) {
                TextField("Message or image prompt…", text: $draft, axis: .vertical)
                    .lineLimit(1...5)
                    .padding(12)
                    .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 18))
                    .disabled(token == nil || isSending || isGeneratingImage)
                Button {
                    Task { await generateImage() }
                } label: {
                    Image(systemName: "photo.badge.plus")
                        .font(.title3)
                        .frame(width: 42, height: 42)
                }
                .accessibilityLabel("Generate image")
                .disabled(!canGenerateImage)
                Button {
                    Task { await sendMessage() }
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.headline)
                        .frame(width: 42, height: 42)
                        .background(Color.pink, in: Circle())
                }
                .accessibilityLabel("Send message")
                .disabled(!canSendMessage)
            }
            Text("Free catalog models only. Usage, availability, and provider safeguards may vary.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding()
        .background(.black.opacity(0.25))
    }

    private var canSendMessage: Bool {
        token != nil && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !selectedTextModel.isEmpty && !isSending && !isGeneratingImage
    }

    private var canGenerateImage: Bool {
        token != nil && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !selectedImageModel.isEmpty && !isSending && !isGeneratingImage
    }

    private func beginAuthorization() {
        authTask = Task {
            do {
                let approvedToken = try await PollinationsOAuth.authorize { code in
                    deviceCode = code
                }
                try Keychain.save(approvedToken)
                token = approvedToken
                deviceCode = nil
                authTask = nil
            } catch is CancellationError {
                authTask = nil
                deviceCode = nil
            } catch {
                authTask = nil
                deviceCode = nil
                errorMessage = error.localizedDescription
            }
        }
    }

    private func loadModels() async {
        guard !loadingModels else { return }
        loadingModels = true
        defer { loadingModels = false }
        async let textRequest = ModelOption.fetch(from: "https://gen.pollinations.ai/text/models?free=true&limit=100")
        async let imageRequest = ModelOption.fetch(from: "https://gen.pollinations.ai/image/models?free=true&limit=100")
        var catalogErrors: [String] = []
        do {
            let newText = try await textRequest
            textModels = newText
            if !newText.contains(where: { $0.id == selectedTextModel }) {
                selectedTextModel = newText.first?.id ?? ""
            }
        } catch {
            textModels = []
            catalogErrors.append("Chat models: \(error.localizedDescription)")
        }
        do {
            let newImage = try await imageRequest
            imageModels = newImage
            if !newImage.contains(where: { $0.id == selectedImageModel }) {
                selectedImageModel = newImage.first?.id ?? ""
            }
        } catch {
            imageModels = []
            catalogErrors.append("Image models: \(error.localizedDescription)")
        }
        if !catalogErrors.isEmpty {
            errorMessage = catalogErrors.joined(separator: "\n")
        }
    }

    private func sendMessage() async {
        guard canSendMessage, let token else { return }
        let prompt = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = ""
        messages.append(ChatMessage(role: "user", text: prompt))
        isSending = true
        defer { isSending = false }

        do {
            let endpoint = URL(string: "https://gen.pollinations.ai/v1/chat/completions")!
            var request = URLRequest(url: endpoint)
            request.httpMethod = "POST"
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")

            var chatMessages = [ChatCompletionRequest.Message(role: "system", content: systemPrompt)]
            chatMessages += messages.suffix(20).filter { $0.imageData == nil }.map {
                ChatCompletionRequest.Message(role: $0.role, content: $0.text)
            }
            let payload = ChatCompletionRequest(
                model: selectedTextModel,
                messages: chatMessages
            )
            request.httpBody = try JSONEncoder().encode(payload)
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw AppError.message("The provider returned an invalid chat response.")
            }
            guard (200..<300).contains(http.statusCode) else {
                throw AppError.message(providerError(from: http, body: data))
            }
            let answer = try Self.chatText(from: data)
            messages.append(ChatMessage(role: "assistant", text: answer))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func generateImage() async {
        guard canGenerateImage, let token else { return }
        let prompt = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = ""
        messages.append(ChatMessage(role: "user", text: "Create an image: \(prompt)"))
        isGeneratingImage = true
        defer { isGeneratingImage = false }

        do {
            var components = URLComponents()
            components.scheme = "https"
            components.host = "gen.pollinations.ai"
            let pathCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
            let imagePrompt = "\(selectedCharacter.appearance). Scene: \(prompt)"
            guard let encodedPrompt = imagePrompt.addingPercentEncoding(withAllowedCharacters: pathCharacters) else {
                throw AppError.message("The image prompt could not be encoded.")
            }
            components.percentEncodedPath = "/image/\(encodedPrompt)"
            components.queryItems = [
                URLQueryItem(name: "model", value: selectedImageModel),
                URLQueryItem(name: "width", value: "768"),
                URLQueryItem(name: "height", value: "768")
            ]
            guard let url = components.url else {
                throw AppError.message("Could not create an image request URL.")
            }
            var request = URLRequest(url: url)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw AppError.message("The provider returned an invalid image response.")
            }
            guard (200..<300).contains(http.statusCode) else {
                throw AppError.message(providerError(from: http, body: data))
            }
            guard (http.mimeType ?? "").hasPrefix("image/"),
                  UIImage(data: data) != nil else {
                throw AppError.message("The provider response was not a valid image.")
            }
            messages.append(ChatMessage(role: "assistant", text: "Generated image", imageData: data))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private static func chatText(from data: Data) throws -> String {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] else {
            throw AppError.message("The provider returned an unreadable chat response.")
        }
        if let text = content as? String, !text.isEmpty { return text }
        if let parts = content as? [[String: Any]] {
            let text = parts.compactMap { $0["text"] as? String }.joined()
            if !text.isEmpty { return text }
        }
        throw AppError.message("The selected model returned no text.")
    }
}

private struct CharacterPickerView: View {
    @Environment(\.dismiss) private var dismiss

    let selectedCharacterID: String
    let onSelect: (ChatCharacter) -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    Text("Choose who you want to chat with. Each character is fictional and an adult.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    ForEach(ChatCharacter.choices) { character in
                        Button {
                            onSelect(character)
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: character.symbol)
                                    .font(.title2)
                                    .foregroundStyle(.pink)
                                    .frame(width: 42, height: 42)
                                    .background(.pink.opacity(0.12), in: Circle())

                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text("\(character.name), \(character.age)")
                                            .font(.headline)
                                        Text(character.pronouns)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                        if character.id == selectedCharacterID {
                                            Image(systemName: "checkmark.circle.fill")
                                                .foregroundStyle(.pink)
                                        }
                                    }
                                    Text(character.tagline)
                                        .font(.subheadline)
                                    Text(character.personality.capitalized)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(12)
                            .background(
                                character.id == selectedCharacterID
                                    ? Color.pink.opacity(0.16)
                                    : Color.white.opacity(0.06),
                                in: RoundedRectangle(cornerRadius: 14)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding()
            }
            .background(Color(red: 0.055, green: 0.045, blue: 0.075).ignoresSafeArea())
            .navigationTitle("Characters")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

private struct MessageBubble: View {
    let message: ChatMessage

    var body: some View {
        HStack {
            if message.role == "assistant" { bubble }
            else {
                Spacer(minLength: 45)
                bubble
                    .background(Color.pink.opacity(0.28), in: RoundedRectangle(cornerRadius: 16))
            }
            if message.role == "assistant" { Spacer(minLength: 45) }
        }
        .padding(.horizontal)
    }

    @ViewBuilder
    private var bubble: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(message.text)
                .font(.body)
                .textSelection(.enabled)
            if let data = message.imageData, let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(alignment: .bottomTrailing) {
                        ShareLink(item: Image(uiImage: image), preview: SharePreview("AfterDark image")) {
                            Image(systemName: "square.and.arrow.up")
                                .padding(10)
                                .background(.black.opacity(0.65), in: Circle())
                        }
                        .padding(8)
                        .accessibilityLabel("Share generated image")
                    }
            }
        }
        .padding(12)
        .frame(maxWidth: 320, alignment: .leading)
        .background(
            message.role == "assistant" ? Color.white.opacity(0.08) : Color.pink.opacity(0.28),
            in: RoundedRectangle(cornerRadius: 16)
        )
    }
}
