import SwiftUI
import PhotosUI

/// Native chat view for a Claude/Codex session — renders the transcript as
/// bubbles instead of replaying the Mac terminal (whose full-screen TUI is sized
/// for the Mac's width and reads terribly on a phone).
struct ChatScreen: View {
    @EnvironmentObject private var client: NexusClient
    let session: RemoteSession

    @State private var draft = ""
    @State private var pickerItem: PhotosPickerItem?
    @State private var pendingImage: Data?
    @State private var improving = false
    @FocusState private var inputFocused: Bool

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespaces).isEmpty || pendingImage != nil
    }

    var body: some View {
        messageList
            // Composer pinned above the keyboard: a bottom safe-area inset avoids
            // the layout jump you get when it lives inside the scroll container.
            .safeAreaInset(edge: .bottom, spacing: 0) { composer }
            .background(Theme.background)
            .onAppear { client.openChat(session.id) }
            .onDisappear { client.closeChat(session.id) }
            .onChange(of: pickerItem) { _, item in loadPick(item) }
    }

    private var composer: some View {
        VStack(spacing: 0) {
            if let prompt = client.prompt {
                PromptCard(prompt: prompt,
                           onChoose: { client.choose(session.id, $0) },
                           onKey: { client.sendKey(session.id, $0) })
            }
            InputBar(draft: $draft, pickerItem: $pickerItem, pendingImage: $pendingImage,
                     focus: $inputFocused, busy: client.busy, improving: improving,
                     canSend: canSend, onSend: send, onStop: { client.interrupt(session.id) },
                     onImprove: improveDraft)
        }
    }

    // MARK: Messages

    /// A ScrollView anchored to the bottom. Natively stays pinned to the newest
    /// message when content grows or the keyboard appears, and scrolls freely once
    /// the user drags up — standard chat behavior, no manual scroll timing.
    private var messageList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(client.chat) { ChatBubble(message: $0) }
                ForEach(client.pending) { msg in
                    // Only offer the X while the send is still cancellable. Once
                    // delivered it renders as a normal sent message — a busy agent
                    // QUEUES it, so it can be legitimately absent from the transcript
                    // for minutes, and showing it dimmed-with-an-X made it look
                    // un-sent and invited an accidental interrupt.
                    if msg.delivered {
                        ChatBubble(message: msg)
                    } else {
                        ChatBubble(message: msg, onCancel: { cancelAndEdit(msg) }).opacity(0.55)
                    }
                }
                if client.busy {
                    HStack { TypingIndicator(activity: client.activity); Spacer(minLength: 40) }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { dismissKeyboard() }
        }
        .defaultScrollAnchor(.bottom)
        .scrollDismissesKeyboard(.interactively)
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    // MARK: Sending

    /// Cancel a pending message and drop its text back into the box to edit and
    /// resend (you usually cancel because you want to change it).
    private func cancelAndEdit(_ msg: ChatMessage) {
        client.cancelPending(msg.id)
        if draft.trimmingCharacters(in: .whitespaces).isEmpty { draft = msg.text }
        inputFocused = true
    }

    /// Ask the built-in prompt improver to rewrite the current draft in place.
    private func improveDraft() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !improving else { return }
        improving = true
        client.onImproved = { improved in
            draft = improved
            improving = false
        }
        client.improve(text)
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if let image = pendingImage {
            client.sendImage(session.id, data: image, ext: "jpg", caption: text)
            pendingImage = nil
            draft = ""
        } else if !text.isEmpty {
            client.say(session.id, text)
            draft = ""
        }
    }

    /// Load + downscale a picked photo into a pending attachment (does NOT send —
    /// the user types a prompt first, then taps send).
    private func loadPick(_ item: PhotosPickerItem?) {
        guard let item else { return }
        Task {
            if let data = try? await item.loadTransferable(type: Data.self),
               let payload = ImagePayload.downscaled(data) {
                await MainActor.run { pendingImage = payload.data }
            }
            await MainActor.run { pickerItem = nil }
        }
    }
}

// MARK: - Bubble

private struct ChatBubble: View {
    @EnvironmentObject private var client: NexusClient
    let message: ChatMessage
    var onCancel: (() -> Void)? = nil

    var body: some View {
        switch message.role {
        case "user":
            HStack(spacing: 8) {
                Spacer(minLength: 40)
                if let onCancel {
                    Button(action: onCancel) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(Theme.danger)
                    }
                }
                Text(message.text)
                    .font(.system(size: 15))
                    .foregroundStyle(Theme.background)
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .background(Theme.accent, in: RoundedRectangle(cornerRadius: 14))
                    .textSelection(.enabled)
            }
        case "tool":
            HStack(spacing: 6) {
                Image(systemName: "wrench.and.screwdriver.fill").font(.system(size: 10))
                Text(message.tool ?? "tool").font(.system(size: 12, weight: .semibold, design: .monospaced))
                Text(message.text).font(.system(size: 12, design: .monospaced)).lineLimit(1).truncationMode(.middle)
            }
            .foregroundStyle(Theme.textDim)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 8))
        case "userImage":
            HStack {
                Spacer(minLength: 40)
                ChatImage(path: message.text)
            }
        case "image":
            HStack {
                ChatImage(path: message.text)
                Spacer(minLength: 40)
            }
        default: // assistant
            HStack {
                MarkdownText(text: message.text)
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .background(Theme.panelRaised, in: RoundedRectangle(cornerRadius: 14))
                    .textSelection(.enabled)
                Spacer(minLength: 40)
            }
        }
    }
}

// MARK: - Inline image

private struct ChatImage: View {
    @EnvironmentObject private var client: NexusClient
    let path: String

    var body: some View {
        Group {
            if let data = client.imageCache[path], let ui = UIImage(data: data) {
                Image(uiImage: ui)
                    .resizable().scaledToFit()
                    .frame(maxWidth: 260, maxHeight: 320)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            } else {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Theme.panel)
                    .frame(width: 180, height: 120)
                    .overlay(ProgressView())
            }
        }
        .onAppear { client.requestImage(path) }
    }
}

// MARK: - Input bar

private struct InputBar: View {
    @Binding var draft: String
    @Binding var pickerItem: PhotosPickerItem?
    @Binding var pendingImage: Data?
    var focus: FocusState<Bool>.Binding
    let busy: Bool
    let improving: Bool
    let canSend: Bool
    let onSend: () -> Void
    let onStop: () -> Void
    let onImprove: () -> Void

    private var hasText: Bool { !draft.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        VStack(spacing: 8) {
            if let data = pendingImage, let ui = UIImage(data: data) {
                HStack {
                    ZStack(alignment: .topTrailing) {
                        Image(uiImage: ui).resizable().scaledToFill()
                            .frame(width: 64, height: 64)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                        Button { pendingImage = nil } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 18))
                                .foregroundStyle(.white, .black.opacity(0.6))
                        }
                        .offset(x: 6, y: -6)
                    }
                    Spacer()
                }
                .padding(.leading, 4)
            }
            HStack(spacing: 8) {
                TextField("Message…", text: $draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1...5)
                    .focused(focus)
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: 18))
                Button(action: onImprove) {
                    if improving {
                        ProgressView().controlSize(.small).tint(Theme.accent).frame(width: 26)
                    } else {
                        Image(systemName: "wand.and.stars")
                            .font(.system(size: 22))
                            .foregroundStyle(hasText ? Theme.accent : Theme.textDim)
                    }
                }
                .disabled(!hasText || improving)
                PhotosPicker(selection: $pickerItem, matching: .images) {
                    Image(systemName: "plus.circle")
                        .font(.system(size: 26))
                        .foregroundStyle(Theme.textSecondary)
                }
                if busy {
                    Button(action: onStop) {
                        Image(systemName: "stop.circle.fill")
                            .font(.system(size: 30))
                            .foregroundStyle(Theme.danger)
                    }
                }
                Button(action: onSend) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(canSend ? Theme.accent : Theme.textDim)
                }
                .disabled(!canSend)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(Theme.background)
    }
}
