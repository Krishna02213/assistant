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
    struct Management: Decodable {
        struct Invoice: Decodable, Identifiable { let invoice_id: String; let included_seconds: Int; let refund_state: String?; var id: String { invoice_id } }
        let available: Bool; let refund_available: Bool; let provider_status: String?; let cancel_state: String; let invoices: [Invoice]
    }
    let test_mode: Bool
    let plan: Plan
    let checkout: Checkout?
    var management: Management? = nil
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
        if let management {
            guard ["none","requested","confirmed"].contains(management.cancel_state), management.invoices.count <= 120,
                  Set(management.invoices.map(\.id)).count == management.invoices.count,
                  management.invoices.allSatisfy({$0.invoice_id.range(of:#"^inv_[A-Za-z0-9]{1,80}$"#,options:.regularExpression) != nil && (60...86_400_000).contains($0.included_seconds) && ($0.refund_state == nil || ["requested","pending","processed","failed"].contains($0.refund_state!))}) else { throw PreviewSubscriptionError.invalid }
        }
        return self
    }
}
@MainActor
protocol PreviewSubscriptionService {
    func subscription(_ persona: PreviewPersona) async throws -> PreviewSubscription
    func createSubscription(_ persona: PreviewPersona, key: String) async throws -> PreviewSubscription
    func manageSubscription(_ persona: PreviewPersona, action: String) async throws -> PreviewSubscription
}
extension PreviewSubscriptionService {
    func manageSubscription(_ persona: PreviewPersona, action: String) async throws -> PreviewSubscription { throw PreviewSubscriptionError.unavailable }
}
extension PreviewBackendClient: PreviewSubscriptionService {
    func manageSubscription(_ persona: PreviewPersona, action: String) async throws -> PreviewSubscription {
        guard managedMode, persona.isManaged, action == "cancel" || action == "recover" || action.range(of:#"^refund/inv_[A-Za-z0-9]{1,80}$"#,options:.regularExpression) != nil else { throw PreviewSubscriptionError.invalid }
        let value: PreviewSubscription = try await request("v1/subscription/"+action,persona:persona,method:"POST")
        return try value.validated()
    }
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
        guard snapshot.management?.cancel_state == nil || snapshot.management?.cancel_state == "none" else { message = "Cancellation requested. Recover payment status to confirm it."; return nil }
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
    func manage(_ action: String) async {
        guard !isBusy, let persona, let service, snapshot?.management?.available == true else { return }
        let current = generation; isBusy = true; message = nil
        let task = Task { try await service.manageSubscription(persona,action:action) }; request = task
        defer { if current == generation { isBusy = false; request = nil } }
        do { let value = try await task.value.validated(); guard current == generation else { return }; snapshot = value }
        catch { guard current == generation else { return }; message = "Payment action could not be confirmed. Stop any running session, then recover payment status. Do not repeat a payment or refund." }
    }
}

struct PreviewSubscriptionPanel: View {
    @ObservedObject var model: PreviewSubscriptionModel
    let refreshBalance: () async -> Void
    @State private var confirmation: String?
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
                if let management = value.management, management.available {
                    Text("Provider status: \(management.provider_status ?? "not checked") · Cancellation: \(management.cancel_state)").font(.caption)
                    Button("Recover payment status") { Task { await model.manage("recover"); await refreshBalance() } }.disabled(model.isBusy)
                    if value.checkout != nil && management.cancel_state == "none" {
                        Button("Cancel test subscription",role:.destructive) { confirmation = "cancel" }.disabled(model.isBusy)
                    }
                    if management.refund_available {
                        ForEach(management.invoices) { invoice in
                            if let state = invoice.refund_state { Text("\(invoice.invoice_id): refund \(state)").font(.caption) }
                            else { Button("Refund test charge \(invoice.invoice_id)",role:.destructive) { confirmation = "refund/"+invoice.invoice_id }.disabled(model.isBusy) }
                        }
                        Text("Full test refunds require the corresponding minutes unused and no open session. Refunds remove those minutes; cancellation stops future charges separately.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text("Returning from checkout does not grant minutes. After payment verification, refresh your balance.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button("Refresh payment and balance") { Task { await model.refresh(); await refreshBalance() } }.disabled(model.isBusy)
            if model.isBusy { ProgressView().controlSize(.small) }
            if let message = model.message { Text(message).font(.caption).foregroundStyle(.orange) }
        }.fixedSize(horizontal:false,vertical:true)
        .confirmationDialog("Confirm test payment action",isPresented:Binding(get:{confirmation != nil},set:{if !$0 {confirmation = nil}}),titleVisibility:.visible) {
            Button(confirmation == "cancel" ? "Cancel subscription now" : "Request full test refund",role:.destructive) {
                let action = confirmation; confirmation = nil
                if let action { Task { await model.manage(action); await refreshBalance() } }
            }
            Button("Keep subscription",role:.cancel) { confirmation = nil }
        } message: { Text(confirmation == "cancel" ? "Stops future renewal charges. Already included minutes remain available." : "Removes the full invoice allowance while the refund is pending. Uncertain outcomes require recovery.") }
    }
}
