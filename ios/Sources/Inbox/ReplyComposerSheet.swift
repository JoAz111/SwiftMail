import SwiftUI
import ZenMailCore

struct VoiceReplyView: View {
    // Keep the reviewed message paired with this draft across inbox updates.
    @State private var thread: CompanionThread
    @Bindable var mailbox: MailboxStore

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isEditorFocused: Bool

    @State private var transcriber = OnDeviceSpeechTranscriber()
    @State private var draft: String
    @State private var isReviewingDraft = false
    @State private var showsVoiceError = false

    init(thread: CompanionThread, mailbox: MailboxStore) {
        _thread = State(initialValue: thread)
        self.mailbox = mailbox
        _draft = State(initialValue: Self.suggestedReply(for: thread))
    }

    var body: some View {
        VStack(spacing: 0) {
            replyHeader

            Divider()
                .overlay(ZenMobilePalette.border)

            GeometryReader { proxy in
                ScrollView {
                    VStack(spacing: 14) {
                        emailDetailCard
                            .frame(
                                minHeight: max(
                                    180,
                                    min(340, proxy.size.height * 0.42)
                                )
                            )

                        voiceComposer
                            .frame(minHeight: 210)
                    }
                    .padding(.horizontal, ZenMobileMetrics.screenInset)
                    .padding(.top, 12)
                    .padding(.bottom, 18)
                }
                .scrollDismissesKeyboard(.interactively)
                .scrollIndicators(.hidden)
            }
        }
        .background(ZenMobilePalette.surfaceSubtle.ignoresSafeArea())
        .toolbarVisibility(.hidden, for: .navigationBar)
        .alert("Voice reply unavailable", isPresented: $showsVoiceError) {
            Button("Edit reply") {
                isReviewingDraft = true
                isEditorFocused = true
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(transcriber.errorMessage ?? "Use the keyboard microphone or type your reply.")
        }
        .onChange(of: transcriber.transcript) { _, transcript in
            guard !transcript.isEmpty else { return }
            draft = transcript
        }
        .onDisappear {
            transcriber.stop()
        }
    }

    private var replyHeader: some View {
        HStack(spacing: 11) {
            Button("Back", systemImage: "chevron.left") {
                dismiss()
            }
            .labelStyle(.iconOnly)
            .font(.system(size: 16, weight: .semibold))
            .frame(
                width: ZenMobileMetrics.minimumHitTarget,
                height: ZenMobileMetrics.minimumHitTarget
            )
            .foregroundStyle(ZenMobilePalette.interactiveInk)
            .zenGlassSurface(
                radius: ZenMobileMetrics.minimumHitTarget / 2,
                isInteractive: true
            )
            .buttonStyle(ZenQuietButtonStyle())
            .accessibilityIdentifier("voice-reply-back")

            VStack(alignment: .leading, spacing: 1) {
                Text("Reply to \(thread.sender)")
                    .font(ZenMobileType.rowSender)
                    .foregroundStyle(ZenMobilePalette.textPrimary)
                    .lineLimit(1)

                Text(thread.subject)
                    .font(ZenMobileType.micro)
                    .foregroundStyle(ZenMobilePalette.textMuted)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            ShareLink(item: thread.body) {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(
                        width: ZenMobileMetrics.minimumHitTarget,
                        height: ZenMobileMetrics.minimumHitTarget
                    )
            }
            .foregroundStyle(ZenMobilePalette.interactiveInk)
            .zenGlassSurface(
                radius: ZenMobileMetrics.minimumHitTarget / 2,
                isInteractive: true
            )
            .buttonStyle(ZenQuietButtonStyle())
            .accessibilityLabel("Share message")
            .accessibilityIdentifier("voice-reply-share")
        }
        .padding(.horizontal, ZenMobileMetrics.screenInset)
        .frame(minHeight: 58)
        .background(ZenMobilePalette.surface)
    }

    private var emailDetailCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(displaySubject)
                .font(ZenMobileType.rowSender)
                .foregroundStyle(ZenMobilePalette.textPrimary)

            SenderHeader(thread: thread)
                .padding(.top, 12)

            Text(thread.body)
                .font(ZenMobileType.body)
                .foregroundStyle(ZenMobilePalette.textPrimary)
                .lineSpacing(1)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 16)

            Spacer(minLength: 8)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .zenCard()
    }

    private var voiceComposer: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Voice reply")
                    .font(ZenMobileType.rowSender)
                    .foregroundStyle(ZenMobilePalette.textPrimary)

                Spacer()

                Text("Review before send")
                    .font(ZenMobileType.micro.weight(.semibold))
                    .foregroundStyle(ZenMobilePalette.textSecondary)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(ZenMobilePalette.surfaceSubtle, in: Capsule())
            }

            Text(isReviewingDraft ? "DRAFT" : "LIVE TRANSCRIPT")
                .font(ZenMobileType.micro.weight(.semibold))
                .foregroundStyle(ZenMobilePalette.textMuted)
                .tracking(0.15)

            Group {
                if isReviewingDraft {
                    TextEditor(text: $draft)
                        .font(ZenMobileType.body)
                        .foregroundStyle(ZenMobilePalette.textPrimary)
                        .scrollContentBackground(.hidden)
                        .focused($isEditorFocused)
                        .writingToolsBehavior(.complete)
                        .accessibilityLabel("Reply draft")
                        .accessibilityIdentifier("voice-reply-editor")
                } else {
                    Text("“\(draft)”")
                        .font(ZenMobileType.body)
                        .foregroundStyle(ZenMobilePalette.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentTransition(.numericText())
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, minHeight: 61, alignment: .topLeading)
            .background(
                ZenMobilePalette.canvas,
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )

            if isReviewingDraft {
                draftActions
            } else {
                voiceCaptureButton
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .zenCard(shadow: true)
    }

    private var voiceCaptureButton: some View {
        Button {
            isReviewingDraft = true
            isEditorFocused = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "waveform")
                    .font(.system(size: 24, weight: .medium))
                    .symbolEffect(
                        .variableColor.iterative,
                        isActive: transcriber.isRecording && !reduceMotion
                    )

                Text(transcriber.isRecording ? "Release to create draft" : "Hold to speak")
                    .font(ZenMobileType.control)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 18)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(
                Color(red: 0.035, green: 0.035, blue: 0.039),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
        }
        .buttonStyle(.plain)
        .accessibilityHint("Hold to transcribe on device, or tap to edit with system dictation")
        .accessibilityIdentifier("voice-reply-capture")
        .onLongPressGesture(
            minimumDuration: 0.08,
            maximumDistance: 40,
            pressing: { isPressing in
                if isPressing {
                    Task {
                        do {
                            try await transcriber.start()
                        } catch {
                            showsVoiceError = true
                        }
                    }
                } else if transcriber.isRecording {
                    transcriber.stop()
                    isReviewingDraft = true
                }
            },
            perform: {}
        )
    }

    private var draftActions: some View {
        HStack(spacing: 10) {
            Button {
                isEditorFocused = true
            } label: {
                Label("Dictate", systemImage: "waveform")
            }
            .font(ZenMobileType.control)
            .foregroundStyle(ZenMobilePalette.interactiveInk)
            .frame(maxWidth: .infinity, minHeight: 48)
            .zenGlassSurface(radius: 15, isInteractive: true)

            Button {
                if mailbox.sendReply(draft, to: thread) != nil { dismiss() }
            } label: {
                Label("Send reply", systemImage: "paperplane.fill")
            }
            .font(ZenMobileType.control)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(
                ZenMobilePalette.action,
                in: RoundedRectangle(cornerRadius: 15, style: .continuous)
            )
            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityIdentifier("voice-reply-send")
        }
        .buttonStyle(.plain)
    }

    private var displaySubject: String {
        thread.subject
    }

    private static func suggestedReply(for thread: CompanionThread) -> String {
        return ""
    }
}
