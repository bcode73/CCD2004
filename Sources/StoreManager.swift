import Foundation
import StoreKit

/// StoreKit 2 manager for the single non-consumable "lifetime" unlock,
/// plus the free-tier export counter.
@MainActor
final class StoreManager: ObservableObject {
    static let lifetimeProductID = "com.ccd2004.lifetime"
    static let freeExportLimit = 3
    static let fallbackPrice = "$2.99"

    private static let exportsUsedKey = "ccd2004.freeExportsUsed"
    private static let proCacheKey = "ccd2004.isProCached"

    @Published private(set) var product: Product?
    @Published private(set) var isPro: Bool
    @Published private(set) var freeExportsUsed: Int
    @Published private(set) var isPurchasing = false
    @Published private(set) var isRestoring = false
    @Published var lastError: String?

    private let defaults: UserDefaults
    private var updatesTask: Task<Void, Never>?
    /// Exports already counted this launch (same photo + same look exported twice only counts once).
    private var countedExportTokens = Set<String>()
    /// Only ever set by `demoUnlock()` in Debug builds.
    private var demoUnlocked = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.isPro = defaults.bool(forKey: Self.proCacheKey)
        self.freeExportsUsed = defaults.integer(forKey: Self.exportsUsedKey)

        updatesTask = Task { [weak self] in
            for await update in Transaction.updates {
                await self?.handle(update)
            }
        }
        Task { [weak self] in
            await self?.loadProducts()
            await self?.refreshEntitlements()
        }
    }

    // MARK: Free tier

    var remainingFreeExports: Int {
        max(0, Self.freeExportLimit - freeExportsUsed)
    }

    var displayPrice: String {
        product?.displayPrice ?? Self.fallbackPrice
    }

    func canExport(token: String) -> Bool {
        isPro || remainingFreeExports > 0 || countedExportTokens.contains(token)
    }

    /// Free exports a batch would use (looks already exported this launch are free).
    func exportsNeeded(for tokens: [String]) -> Int {
        isPro ? 0 : Set(tokens).subtracting(countedExportTokens).count
    }

    func canExport(tokens: [String]) -> Bool {
        isPro || exportsNeeded(for: tokens) <= remainingFreeExports
    }

    func registerExport(token: String) {
        guard !isPro, !countedExportTokens.contains(token) else { return }
        countedExportTokens.insert(token)
        freeExportsUsed += 1
        defaults.set(freeExportsUsed, forKey: Self.exportsUsedKey)
    }

    // MARK: Products

    func loadProducts() async {
        do {
            let products = try await Product.products(for: [Self.lifetimeProductID])
            product = products.first { $0.id == Self.lifetimeProductID }
        } catch {
            product = nil
        }
    }

    // MARK: Purchase

    /// Returns true when the purchase completed and Pro is unlocked.
    @discardableResult
    func purchase() async -> Bool {
        guard !isPurchasing else { return false }
        if product == nil {
            await loadProducts()
        }
        guard let product else {
            lastError = "CCD2004 Pro isn't available from the App Store right now. Please try again in a little while."
            return false
        }

        isPurchasing = true
        defer { isPurchasing = false }

        do {
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                let transaction = try checkVerified(verification)
                await transaction.finish()
                await refreshEntitlements()
                return isPro
            case .userCancelled:
                return false
            case .pending:
                lastError = "Your purchase is pending approval. Pro unlocks automatically once it's approved."
                return false
            @unknown default:
                return false
            }
        } catch {
            lastError = "Purchase failed: \(error.localizedDescription)"
            return false
        }
    }

    /// Mandatory "Restore Purchases": syncs with the App Store and re-reads entitlements.
    func restorePurchases() async {
        guard !isRestoring else { return }
        isRestoring = true
        defer { isRestoring = false }

        do {
            try await AppStore.sync()
        } catch {
            if let storeError = error as? StoreKitError, case .userCancelled = storeError {
                return
            }
            lastError = "Restore failed: \(error.localizedDescription)"
            return
        }
        await refreshEntitlements()
        if !isPro {
            lastError = "No previous CCD2004 Pro purchase was found for this Apple ID."
        }
    }

    // MARK: Entitlements

    func refreshEntitlements() async {
        var unlocked = false
        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result else { continue }
            if transaction.productID == Self.lifetimeProductID && transaction.revocationDate == nil {
                unlocked = true
            }
        }
        setPro(unlocked)
    }

    private func handle(_ update: VerificationResult<Transaction>) async {
        guard case .verified(let transaction) = update else { return }
        if transaction.productID == Self.lifetimeProductID {
            setPro(transaction.revocationDate == nil)
        }
        await transaction.finish()
    }

    private func setPro(_ value: Bool) {
        isPro = value || demoUnlocked
        defaults.set(value, forKey: Self.proCacheKey)
    }

    #if DEBUG
    /// Debug-only: lets the screenshot workflow show Pro presets without a purchase.
    func demoUnlock() {
        demoUnlocked = true
        isPro = true
    }
    #endif

    private func checkVerified<T>(_ result: VerificationResult<T>) throws -> T {
        switch result {
        case .unverified(_, let error):
            throw error
        case .verified(let value):
            return value
        }
    }
}
