import Foundation
import Observation
import StoreKit

@MainActor
@Observable
final class TipJar {
    enum PurchaseFeedback {
        case thankYou
        case pending
        case failed
    }

    static let quantities = 1...10

    private static let productIDs: Set<String> = [
        "com.rexhep.InkAndEcho.tip.1",
        "com.rexhep.InkAndEcho.tip.5",
        "com.rexhep.InkAndEcho.tip.10"
    ]

    private(set) var products: [Product] = []
    private(set) var isPurchasing = false

    @ObservationIgnored private var updatesTask: Task<Void, Never>?
    @ObservationIgnored private var unfinishedTask: Task<Void, Never>?
    @ObservationIgnored private var catalogTask: Task<Void, Never>?
    @ObservationIgnored private var nextCatalogAttempt: ContinuousClock.Instant?
    @ObservationIgnored private var finishingTransactions: [UInt64: Task<Void, Never>] = [:]
    @ObservationIgnored private var finishedTransactions: Set<UInt64> = []

    init() {
        updatesTask = Task { [weak self] in
            for await result in StoreKit.Transaction.updates {
                guard let self else { return }
                _ = await self.finishVerifiedTip(result)
            }
        }
        unfinishedTask = Task { [weak self] in
            for await result in StoreKit.Transaction.unfinished {
                guard let self else { return }
                _ = await self.finishVerifiedTip(result)
            }
        }
    }

    deinit {
        updatesTask?.cancel()
        unfinishedTask?.cancel()
        catalogTask?.cancel()
    }

    func loadProductsIfNeeded() {
        guard products.isEmpty, catalogTask == nil else { return }
        let now = ContinuousClock.now
        if let nextCatalogAttempt, now < nextCatalogAttempt { return }
        // One request at a time, retried on a later Settings visit after a cooldown.
        nextCatalogAttempt = now.advanced(by: .seconds(15))

        catalogTask = Task { [weak self] in
            let timeout = Task { [weak self] in
                try await Task.sleep(for: .seconds(10))
                self?.catalogTask?.cancel()
                self?.catalogTask = nil
            }
            defer { timeout.cancel() }

            let fetched = try? await Product.products(for: Self.productIDs)
            guard !Task.isCancelled, let self else { return }
            self.catalogTask = nil
            let tips = fetched?.filter { $0.type == .consumable } ?? []
            guard Set(tips.map(\.id)) == Self.productIDs else { return }
            self.products = tips.sorted {
                $0.price == $1.price ? $0.id < $1.id : $0.price < $1.price
            }
        }
    }

    func purchase(_ product: Product, quantity: Int) async -> PurchaseFeedback? {
        guard !isPurchasing, Self.quantities.contains(quantity) else { return nil }
        isPurchasing = true
        defer { isPurchasing = false }

        do {
            switch try await product.purchase(options: [.quantity(quantity)]) {
            case .success(let result):
                let finished = await finishVerifiedTip(result, matching: product.id)
                return finished ? .thankYou : .failed
            case .userCancelled:
                return nil
            case .pending:
                return .pending
            @unknown default:
                return .failed
            }
        } catch StoreKitError.userCancelled {
            return nil
        } catch {
            return .failed
        }
    }

    private func finishVerifiedTip(
        _ result: VerificationResult<StoreKit.Transaction>,
        matching productID: String? = nil
    ) async -> Bool {
        guard case .verified(let transaction) = result,
              transaction.productType == .consumable,
              Self.productIDs.contains(transaction.productID),
              productID == nil || productID == transaction.productID else { return false }

        // The launch backlog and updates can both deliver the same transaction.
        if finishedTransactions.contains(transaction.id) { return true }
        if let finishing = finishingTransactions[transaction.id] {
            await finishing.value
            return true
        }

        let finishing = Task { await transaction.finish() }
        finishingTransactions[transaction.id] = finishing
        await finishing.value
        finishedTransactions.insert(transaction.id)
        finishingTransactions[transaction.id] = nil
        return true
    }
}
