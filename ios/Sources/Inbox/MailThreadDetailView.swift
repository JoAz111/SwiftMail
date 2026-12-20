import SwiftUI
import ZenMailCore

struct MailThreadDetailView: View {
    let thread: CompanionThread
    @Bindable var mailbox: MailboxStore
    var allowsReply = true
    let onArchive: (() -> Void)?
    let onLater: (() -> Void)?
    let onTrash: (() -> Void)?
    let onVisibilityChange: (Bool) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    @State private var showsReply = false
    @State private var navigationDragAxis: ReaderDragAxis?
    @State private var readerOffset: CGFloat = 0

    var body: some View {
        ZStack(alignment: .bottom) {
            ZenMobilePalette.surface
                .ignoresSafeArea()

            VStack(spacing: 0) {
                topChrome

                Divider()
                    .overlay(ZenMobilePalette.border)

                messageScroll
            }

            actionDock
                .padding(.horizontal, ZenMobileMetrics.screenInset)
                .padding(.bottom, 8)
        }
        .offset(x: readerOffset)
        .simultaneousGesture(backGesture)
        .navigationBarBackButtonHidden(true)
        .toolbarVisibility(.hidden, for: .navigationBar)
        .onAppear {
            onVisibilityChange(true)
        }
        .onDisappear {
            onVisibilityChange(false)
        }
        .fullScreenCover(isPresented: $showsReply) {
            NavigationStack {
                VoiceReplyView(thread: thread, mailbox: mailbox)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Back", systemImage: "chevron.left") {
                                showsReply = false
                            }
                            .labelStyle(.iconOnly)
                        }
                    }
            }
            .tint(ZenMobilePalette.interactiveInk)
        }
    }

    private var topChrome: some View {
        HStack(spacing: 11) {
            Button("Back", systemImage: "chevron.left") {
                dismiss()
            }
            .labelStyle(.iconOnly)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(ZenMobilePalette.textPrimary)
            .frame(
                width: ZenMobileMetrics.minimumHitTarget,
                height: ZenMobileMetrics.minimumHitTarget
            )
            .zenGlassSurface(
                radius: ZenMobileMetrics.minimumHitTarget / 2,
                isInteractive: true
            )
            .buttonStyle(ZenQuietButtonStyle())
            .accessibilityIdentifier("thread-detail-back")

            VStack(alignment: .leading, spacing: 1) {
                Text(thread.sender)
                    .font(ZenMobileType.rowSender)
                    .foregroundStyle(ZenMobilePalette.textPrimary)
                    .lineLimit(1)

                Text(
                    thread.receivedAt.formatted(
                        date: .abbreviated,
                        time: .shortened
                    )
                )
                .font(ZenMobileType.micro)
                .foregroundStyle(ZenMobilePalette.textMuted)
                .lineLimit(1)
            }

            Spacer(minLength: 8)

            Text(thread.category.title)
                .font(ZenMobileType.micro.weight(.semibold))
                .foregroundStyle(ZenMobilePalette.textSecondary)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .zenGlassSurface(radius: 14)
        }
        .padding(.horizontal, ZenMobileMetrics.screenInset)
        .frame(minHeight: 58)
        .background(ZenMobilePalette.surface)
    }

    private var messageScroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(thread.subject)
                    .font(ZenMobileType.readerSubject)
                    .foregroundStyle(ZenMobilePalette.textPrimary)
                    .tracking(-0.25)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("thread-detail-subject")

                SenderHeader(thread: thread)
                    .padding(.top, 17)

                if let reason = thread.urgencyReason, !reason.isEmpty {
                    Label(reason, systemImage: "sparkle")
                        .font(ZenMobileType.metadata.weight(.medium))
                        .foregroundStyle(ZenMobilePalette.textSecondary)
                        .padding(.horizontal, 11)
                        .frame(minHeight: 32)
                        .background(
                            ZenMobilePalette.surfaceSubtle,
                            in: Capsule()
                        )
                        .padding(.top, 14)
                }

                Divider()
                    .overlay(ZenMobilePalette.border)
                    .padding(.vertical, 20)

                Text(thread.body)
                    .font(ZenMobileType.body)
                    .foregroundStyle(ZenMobilePalette.textPrimary)
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("thread-detail-body")
            }
            .padding(.horizontal, ZenMobileMetrics.screenInset)
            .padding(.top, 18)
            .padding(.bottom, 112)
        }
        .scrollIndicators(.hidden)
        .background(ZenMobilePalette.surface)
    }

    private var actionDock: some View {
        HStack(spacing: 7) {
            if allowsReply {
                dockButton(
                    "Reply",
                    symbol: "arrowshape.turn.up.left",
                    identifier: "thread-detail-reply"
                ) {
                    showsReply = true
                }
            }

            if let onLater {
                dockButton(
                    "Later",
                    symbol: "clock",
                    identifier: "thread-detail-later",
                    action: onLater
                )
            }

            if let onArchive {
                dockButton(
                    "Done",
                    symbol: "archivebox",
                    isPrimary: true,
                    identifier: "thread-detail-done",
                    action: onArchive
                )
            }

            if let onTrash {
                Menu {
                    ShareLink(item: thread.body) {
                        Label(
                            "Share message",
                            systemImage: "square.and.arrow.up"
                        )
                    }

                    Button(
                        "Move to Trash",
                        systemImage: "trash",
                        role: .destructive,
                        action: onTrash
                    )
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(ZenMobilePalette.textSecondary)
                        .frame(
                            width: ZenMobileMetrics.minimumHitTarget,
                            height: ZenMobileMetrics.minimumHitTarget
                        )
                        .zenGlassSurface(
                            radius: 13,
                            isInteractive: true
                        )
                }
                .buttonStyle(ZenQuietButtonStyle())
                .accessibilityLabel("More")
                .accessibilityIdentifier("thread-detail-more")
            } else {
                ShareLink(item: thread.body) {
                    Label(
                        "Share",
                        systemImage: "square.and.arrow.up"
                    )
                    .font(ZenMobileType.metadata.weight(.semibold))
                    .foregroundStyle(ZenMobilePalette.textSecondary)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: ZenMobileMetrics.minimumHitTarget)
                    .zenGlassSurface(
                        radius: 13,
                        isInteractive: true
                    )
                }
                .buttonStyle(ZenQuietButtonStyle())
                .accessibilityIdentifier("thread-detail-share")
            }
        }
        .padding(6)
        .frame(maxWidth: 520)
        .zenGlassSurface(radius: 20)
        .shadow(color: .black.opacity(0.12), radius: 14, y: 7)
        .accessibilityElement(children: .contain)
    }

    private func dockButton(
        _ title: String,
        symbol: String,
        isPrimary: Bool = false,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(ZenMobileType.metadata.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(
                    isPrimary ? .white : ZenMobilePalette.textSecondary
                )
                .frame(maxWidth: .infinity)
                .frame(minHeight: ZenMobileMetrics.minimumHitTarget)
                .background(
                    isPrimary
                        ? ZenMobilePalette.graphite
                        : .clear,
                    in: RoundedRectangle(
                        cornerRadius: 13,
                        style: .continuous
                    )
                )
                .zenGlassSurface(
                    radius: 13,
                    isInteractive: !isPrimary
                )
        }
        .buttonStyle(ZenQuietButtonStyle())
        .accessibilityIdentifier(identifier)
    }

    private var backGesture: some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { value in
                if navigationDragAxis == nil {
                    let horizontal = abs(value.translation.width)
                    let vertical = abs(value.translation.height)

                    guard max(horizontal, vertical) >= 10 else {
                        return
                    }

                    navigationDragAxis = horizontal > vertical * 1.15
                        ? .horizontal
                        : .vertical
                }

                guard navigationDragAxis == .horizontal,
                      value.translation.width > 0
                else {
                    return
                }

                readerOffset = min(
                    48,
                    value.translation.width * 0.22
                )
            }
            .onEnded { value in
                defer {
                    navigationDragAxis = nil
                }

                guard navigationDragAxis == .horizontal else {
                    resetReaderOffset()
                    return
                }

                let translation = value.translation.width
                let projected = value.predictedEndTranslation.width
                let sameDirection = translation > 0 && projected > 0
                let commits = translation >= 72
                    || (
                        translation >= 34
                            && sameDirection
                            && projected >= 132
                    )

                guard commits else {
                    resetReaderOffset()
                    return
                }

                dismiss()
            }
    }

    private func resetReaderOffset() {
        withAnimation(
            ZenMobileMotion.settle(reduceMotion: reduceMotion)
        ) {
            readerOffset = 0
        }
    }
}

private enum ReaderDragAxis {
    case horizontal
    case vertical
}
