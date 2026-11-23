import AppKit
import Combine
import Foundation
import SwiftUI

enum PreviewSubscriptionError: LocalizedError {
    case unavailable, invalid, recovery
    var errorDescription: String? {
        switch self {
        case .unavailable: return "Subscription checkout is unavailable. Refresh its status before trying again."
        case .invalid: return "The subscription response was invalid."
        case .recovery: return "Checkout needs recovery. Refresh its status; if it remains pending, contact support before creating another subscription."
        }
    }
}
struct PreviewSubscription: Decodable {
    struct Plan: Decodable {
        let plan_id: String; let amount: Int; let currency: String; let included_seconds: Int
        let total_count: Int; let interval: String; let rollover: String
        var formattedPrice: String {
            let formatter = NumberFormatter(); formatter.numberStyle = .currency; formatter.currencyCode = currency
            let divisor = pow(10.0, Double(formatter.maximumFractionDigits))
            return formatter.string(from:NSNumber(value:Double(amount) / divisor)) ?? currency
        }
    }
    struct Checkout: Decodable { let id: String; let state: String; let url: String? }
    let test_mode: Bool
    let plan: Plan
    let checkout: Checkout?
    static func url(_ value: String) throws -> URL {
        guard value.count <= 1024, let parts = URLComponents(string:value), parts.scheme == "https", parts.host == "rzp.io",
              parts.port == nil, parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.path.range(of:#"^/rzp/[A-Za-z0-9_-]+$"#,options:.regularExpression) != nil,
              let url = parts.url else { throw PreviewSubscriptionError.invalid }
        return url
    }
    func validated() throws -> Self {
        guard test_mode, plan.plan_id.range(of:#"^plan_[A-Za-z0-9]{1,80}$"#,options:.regularExpression) != nil,
              (1...100_000_000).contains(plan.amount), plan.currency.range(of:#"^[A-Z]{3}$"#,options:.regularExpression) != nil,
              (60...86_400_000).contains(plan.included_seconds), (1...120).contains(plan.total_count),
              plan.interval == "monthly", plan.rollover == "accumulate" else { throw PreviewSubscriptionError.invalid }
        if let checkout {
            guard UUID(uuidString:checkout.id) != nil, ["creating","checkout_open","credited"].contains(checkout.state),
                  checkout.state != "checkout_open" || checkout.url != nil else { throw PreviewSubscriptionError.invalid }
            if let value = checkout.url { _ = try Self.url(value) }
        }
        return self
    }
}
@MainActor
protocol PreviewSubscriptionService {
    func subscription(_ persona: PreviewPersona) async throws -> PreviewSubscription
    func createSubscription(_ persona: PreviewPersona, key: String) async throws -> PreviewSubscription
}
extension PreviewBackendClient: PreviewSubscriptionService {
    func subscription(_ persona: PreviewPersona) async throws -> PreviewSubscription {
        guard managedMode, persona.isManaged else { throw PreviewSubscriptionError.unavailable }
        let value: PreviewSubscription = try await request("v1/subscription",persona:persona)
        return try value.validated()
    }
    func createSubscription(_ persona: PreviewPersona, key: String) async throws -> PreviewSubscription {
        guard managedMode, persona.isManaged else { throw PreviewSubscriptionError.unavailable }
        do {
            let value: PreviewSubscription = try await request("v1/subscription/checkout",persona:persona,method:"POST",key:key)
            return try value.validated()
        } catch { throw PreviewSubscriptionError.recovery }
    }
}
@MainActor
final class PreviewSubscriptionModel: ObservableObject {
    @Published private(set) var snapshot: PreviewSubscription?
    @Published private(set) var isBusy = false
    @Published private(set) var message: String?
    private let service: (any PreviewSubscriptionService)?
    private var persona: PreviewPersona?
    private var key = UUID().uuidString
    private var generation = 0
    private var request: Task<PreviewSubscription, Error>?
    init(service: (any PreviewSubscriptionService)?) { self.service = service }
    func detach() {
        generation += 1; request?.cancel(); request = nil; persona = nil
        snapshot = nil; isBusy = false; message = nil; key = UUID().uuidString
    }
    func attach(_ value: PreviewPersona, enabled: Bool) async {
        guard enabled, value.isManaged, service != nil else { detach(); return }
        if persona?.storageKey != value.storageKey { detach() }
        persona = value
        await refresh()
    }
    func refresh() async {
        guard !isBusy, let persona, let service else { return }
        let current = generation; isBusy = true; message = nil
        let task = Task { try await service.subscription(persona) }; request = task
        defer { if current == generation { isBusy = false; request = nil } }
        do {
            let value = try await task.value.validated()
            guard current == generation else { return }
            snapshot = value
            if value.checkout?.state == "creating" { message = PreviewSubscriptionError.recovery.localizedDescription }
        } catch {
            guard current == generation else { return }
            snapshot = nil; message = PreviewSubscriptionError.unavailable.localizedDescription
        }
    }
    func checkout() async -> URL? {
        guard !isBusy, let persona, let service, let snapshot else { return nil }
        if let existing = snapshot.checkout {
            guard existing.state == "checkout_open", let url = existing.url else {
                message = existing.state == "creating" ? PreviewSubscriptionError.recovery.localizedDescription : "Payment recorded. Refresh your balance to see the included minutes."
                return nil
            }
            return try? PreviewSubscription.url(url)
        }
        let current = generation; isBusy = true; message = nil
        let task = Task { try await service.createSubscription(persona,key:key) }; request = task
        defer { if current == generation { isBusy = false; request = nil } }
        do {
            let value = try await task.value.validated()
            guard current == generation else { return nil }
            self.snapshot = value
            guard value.checkout?.state == "checkout_open", let url = value.checkout?.url else { throw PreviewSubscriptionError.recovery }
            return try PreviewSubscription.url(url)
        } catch {
            guard current == generation else { return nil }
            message = PreviewSubscriptionError.recovery.localizedDescription
            return nil
        }
    }
}

struct PreviewSubscriptionPanel: View {
    @ObservedObject var model: PreviewSubscriptionModel
    let refreshBalance: () async -> Void
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            Divider()
            Text("Subscription · Razorpay test mode").font(.headline)
            if let value = model.snapshot {
                Text("\(value.plan.formattedPrice) per month · \(value.plan.included_seconds / 60)m \(value.plan.included_seconds % 60)s included per successful charge")
                Text("One subscription includes Assistant, AI and transcription. Renews monthly for \(value.plan.total_count) billing cycles. Unused test minutes accumulate. Use test payment details only.")
                    .font(.caption).foregroundStyle(.secondary)
                if value.checkout?.state == "credited" {
                    Text("A verified payment has been credited. This does not confirm the subscription’s current renewal status.").font(.caption)
                } else {
                    Button(value.checkout == nil ? "Open test checkout" : "Continue test checkout") {
                        Task { if let url = await model.checkout() { NSWorkspace.shared.open(url) } }
                    }.disabled(model.isBusy || value.checkout?.state == "creating")
                }
                Text("Returning from checkout does not grant minutes. After payment verification, refresh your balance.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button("Refresh payment and balance") { Task { await model.refresh(); await refreshBalance() } }.disabled(model.isBusy)
            if model.isBusy { ProgressView().controlSize(.small) }
            if let message = model.message { Text(message).font(.caption).foregroundStyle(.orange) }
        }.fixedSize(horizontal:false,vertical:true)
    }
}
