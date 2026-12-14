import SwiftUI

enum PaywallReason: String, Identifiable {
    case exportLimit
    case lockedPreset
    case upgrade

    var id: String { rawValue }

    var headline: String {
        switch self {
        case .exportLimit: "MEMORY CARD FULL"
        case .lockedPreset: "PRO CAMERA"
        case .upgrade: "UPGRADE AVAILABLE"
        }
    }

    var message: String {
        switch self {
        case .exportLimit: "You've used your 3 free exports. Unlock unlimited high-res saves forever."
        case .lockedPreset: "You're previewing a Pro camera. Unlock CCD2004 Pro to save and share with every look, forever."
        case .upgrade: "One tiny payment. Every 2004 camera. No subscription, ever."
        }
    }
}

@MainActor
struct PaywallView: View {
    let reason: PaywallReason

    @EnvironmentObject private var store: StoreManager
    @Environment(\.dismiss) private var dismiss
    @State private var cursorVisible = true
    @State private var scanOffset: CGFloat = -1

    private struct Feature: Identifiable {
        let icon: String
        let title: String
        let detail: String
        var id: String { title }
    }

    private let features: [Feature] = [
        Feature(
            icon: "camera.filters",
            title: "ALL \(CCDPreset.allCases.count) 2004 CAMERAS",
            detail: "Night Flash · Party Flash · Webcam '03 & more"
        ),
        Feature(icon: "infinity", title: "UNLIMITED EXPORTS", detail: "5MP photos, batch saves & before/after clips"),
        Feature(icon: "seal", title: "NO WATERMARK", detail: "Removes the CCD2004 corner mark"),
        Feature(icon: "lock.shield", title: "100% ON-DEVICE", detail: "Your photos never leave your phone")
    ]

    var body: some View {
        ZStack {
            Theme.body.ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                VStack(spacing: 22) {
                    header
                    lcdScreen
                    featureList
                    presetRow
                    purchaseSection
                    legalLinks
                    finePrint
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 32)
            }
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 0.55).repeatForever(autoreverses: true)) {
                cursorVisible = false
            }
            withAnimation(.linear(duration: 2.6).repeatForever(autoreverses: false)) {
                scanOffset = 1
            }
        }
        .onChange(of: store.isPro) { _, unlocked in
            if unlocked {
                Haptics.success()
            }
        }
        .alert(
            "CCD2004",
            isPresented: Binding(
                get: { store.lastError != nil },
                set: { if !$0 { store.lastError = nil } }
            ),
            actions: {
                Button("OK", role: .cancel) { store.lastError = nil }
            },
            message: {
                Text(store.lastError ?? "")
            }
        )
    }

    // MARK: Sections

    private var header: some View {
        HStack {
            Text("CCD2004")
                .font(.system(size: 20, weight: .black, design: .rounded))
                .italic()
                .foregroundStyle(Theme.silverGradient)
            Text("PRO")
                .font(Theme.mono(11, weight: .heavy))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(Theme.stampOrange))
                .foregroundStyle(.black)
            Spacer()
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .heavy))
                    .foregroundStyle(Theme.body)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Theme.brushedSilver))
                    .overlay(Circle().stroke(Theme.silverDark, lineWidth: 1))
            }
            .buttonStyle(TactileButtonStyle())
            .accessibilityLabel("Close")
        }
        .padding(.top, 18)
    }

    private var lcdScreen: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("● PRO MODE")
                    .font(Theme.mono(10))
                    .foregroundStyle(Theme.lcdAmber)
                Spacer()
                BatteryGlyph()
            }
            HStack(spacing: 2) {
                Text(store.isPro ? "ALL UNLOCKED" : reason.headline)
                    .font(Theme.lcd(30))
                    .foregroundStyle(Theme.lcdGreen)
                    .shadow(color: Theme.lcdGreen.opacity(0.7), radius: 6)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                Rectangle()
                    .fill(Theme.lcdGreen)
                    .frame(width: 12, height: 26)
                    .opacity(cursorVisible ? 1 : 0)
            }
            Text(store.isPro ? "Thank you! Every 2004 camera is yours forever." : reason.message)
                .font(Theme.mono(12, weight: .medium))
                .foregroundStyle(Theme.lcdGreen.opacity(0.8))
                .fixedSize(horizontal: false, vertical: true)
            Text("'04 12 12")
                .font(Theme.lcd(18))
                .foregroundStyle(Theme.stampOrange)
                .shadow(color: Theme.stampOrange, radius: 5)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Theme.lcdBackground)
                .overlay(scanline)
                .clipShape(RoundedRectangle(cornerRadius: 10))
        )
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Theme.bezelGradient)
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.silverDark.opacity(0.6), lineWidth: 1))
        )
    }

    private var scanline: some View {
        GeometryReader { proxy in
            LinearGradient(
                colors: [.clear, Theme.lcdGreen.opacity(0.08), .clear],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: proxy.size.height * 0.35)
            .offset(y: scanOffset * proxy.size.height)
        }
        .allowsHitTesting(false)
    }

    private var featureList: some View {
        VStack(spacing: 12) {
            ForEach(features) { feature in
                HStack(spacing: 14) {
                    Image(systemName: feature.icon)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Theme.lcdAmber)
                        .frame(width: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(feature.title)
                            .font(Theme.mono(13, weight: .heavy))
                            .foregroundStyle(Theme.silverLight)
                        Text(feature.detail)
                            .font(Theme.mono(11, weight: .regular))
                            .foregroundStyle(Theme.silver.opacity(0.65))
                    }
                    Spacer()
                    Image(systemName: "checkmark.square.fill")
                        .foregroundStyle(Theme.lcdGreen)
                }
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 14).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.panelHighlight, lineWidth: 1))
    }

    private var presetRow: some View {
        HStack(spacing: 8) {
            ForEach(CCDPreset.allCases) { preset in
                VStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(LinearGradient(
                            colors: [Color(hex: preset.swatchHex.0), Color(hex: preset.swatchHex.1)],
                            startPoint: .top,
                            endPoint: .bottom
                        ))
                        .frame(height: 44)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6).stroke(Theme.silver.opacity(0.4), lineWidth: 1)
                        )
                    Text(preset.displayName)
                        .font(Theme.mono(8, weight: .heavy))
                        .foregroundStyle(Theme.silver)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
            }
        }
    }

    private var purchaseSection: some View {
        VStack(spacing: 12) {
            if store.isPro {
                Button {
                    dismiss()
                } label: {
                    Label("ALL CAMERAS UNLOCKED", systemImage: "checkmark.seal.fill")
                        .font(Theme.mono(15, weight: .heavy))
                        .foregroundStyle(Theme.body)
                        .frame(maxWidth: .infinity)
                        .frame(height: 58)
                        .background(RoundedRectangle(cornerRadius: 16).fill(Theme.lcdGreen))
                }
                .buttonStyle(TactileButtonStyle(pressedScale: 0.97))
            } else {
                Button {
                    Task {
                        let unlocked = await store.purchase()
                        if unlocked {
                            dismiss()
                        }
                    }
                } label: {
                    VStack(spacing: 3) {
                        if store.isPurchasing {
                            ProgressView()
                                .tint(Theme.body)
                        } else {
                            Text("UNLOCK FOR \(store.displayPrice)")
                                .font(Theme.mono(17, weight: .black))
                            Text("ONE-TIME · LIFETIME · NO SUBSCRIPTION")
                                .font(Theme.mono(9, weight: .bold))
                                .opacity(0.7)
                        }
                    }
                    .foregroundStyle(Theme.body)
                    .frame(maxWidth: .infinity)
                    .frame(height: 64)
                    .background(
                        RoundedRectangle(cornerRadius: 16)
                            .fill(Theme.brushedSilver)
                            .shadow(color: Theme.lcdAmber.opacity(0.35), radius: 14)
                    )
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.silverLight, lineWidth: 1))
                }
                .buttonStyle(TactileButtonStyle(pressedScale: 0.97))
                .disabled(store.isPurchasing || store.isRestoring)
            }

            Button {
                Task { await store.restorePurchases() }
            } label: {
                HStack(spacing: 6) {
                    if store.isRestoring {
                        ProgressView()
                            .controlSize(.small)
                            .tint(Theme.silver)
                    }
                    Text("Restore Purchases")
                        .font(Theme.mono(13, weight: .semibold))
                        .underline()
                }
                .foregroundStyle(Theme.silver)
                .frame(height: 36)
            }
            .buttonStyle(TactileButtonStyle())
            .disabled(store.isPurchasing || store.isRestoring)
        }
    }

    private var legalLinks: some View {
        HStack(spacing: 18) {
            Link("Privacy Policy", destination: AppLinks.privacy)
            Link("Terms of Use", destination: AppLinks.terms)
            Link("Support", destination: AppLinks.support)
        }
        .font(Theme.mono(11, weight: .semibold))
        .tint(Theme.silver)
        .foregroundStyle(Theme.silver.opacity(0.8))
    }

    private var finePrint: some View {
        Text("\(store.displayPrice) one-time purchase, charged to your Apple ID. Unlocks all presets, unlimited exports and removes the watermark on this Apple ID. Free tier includes CYBER '04 and \(StoreManager.freeExportLimit) exports.")
            .font(Theme.mono(9, weight: .regular))
            .foregroundStyle(Theme.silver.opacity(0.45))
            .multilineTextAlignment(.center)
    }
}

/// Public website for the app (privacy policy, terms of use, support).
enum AppLinks {
    static let website = URL(string: "https://ccd2004.samsec-studio.com")!
    static let privacy = URL(string: "https://ccd2004.samsec-studio.com/privacy")!
    static let terms = URL(string: "https://ccd2004.samsec-studio.com/terms")!
    static let support = URL(string: "https://ccd2004.samsec-studio.com/support")!
}

/// Tiny 2004-style battery indicator.
struct BatteryGlyph: View {
    var body: some View {
        HStack(spacing: 1) {
            HStack(spacing: 2) {
                ForEach(0..<3, id: \.self) { _ in
                    Rectangle()
                        .fill(Theme.lcdGreen)
                        .frame(width: 4, height: 7)
                }
            }
            .padding(2)
            .overlay(Rectangle().stroke(Theme.lcdGreen, lineWidth: 1))
            Rectangle()
                .fill(Theme.lcdGreen)
                .frame(width: 2, height: 5)
        }
    }
}
