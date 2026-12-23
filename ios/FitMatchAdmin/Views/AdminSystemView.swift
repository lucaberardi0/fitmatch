import SwiftUI

struct AdminSystemView: View {
    @StateObject private var net = AdminNetworkService.shared
    let snapshot: AdminProjectSnapshot?
    let onRefreshAll: () async -> Void
    let onToast: (String) -> Void

    @State private var isTestingServices: Bool = false
    @State private var isVerifyingSecret: Bool = false
    @State private var secretVerificationResult: (ok: Bool, message: String)?
    @State private var isRunningMaintenance: Bool = false

    var body: some View {
        Form {
            // MARK: Cloud & Edge Functions Diagnostics
            Section("Diagnostica Cloud & Edge Functions") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Supabase REST / Postgres")
                            .font(.system(size: 13.5, weight: .semibold))
                        Text("\(net.supabaseProjectRef) • eu-central-1")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    statusPill(
                        online: net.isSupabaseOnline,
                        label: net.isSupabaseOnline ? (net.supabaseLatencyMs.map { "\($0) ms" } ?? "Online") : "Offline"
                    )
                }

                ForEach(net.edgeFunctionStatuses) { ef in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(ef.name)
                                .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                            Text(ef.description)
                                .font(.system(size: 10.5))
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        if let reachable = ef.isReachable {
                            statusPill(
                                online: reachable,
                                label: reachable ? (ef.latencyMs.map { "\($0) ms" } ?? "OK") : "Err"
                            )
                        } else {
                            Text("—")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                    }
                }

                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Backend FastAPI")
                            .font(.system(size: 13.5, weight: .semibold))
                        Text(net.backendURL)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    statusPill(
                        online: net.isBackendOnline,
                        label: net.isBackendOnline ? (net.backendLatencyMs.map { "\($0) ms" } ?? "Online") : "Standby",
                        offlineColor: .orange
                    )
                }

                Button {
                    Task {
                        isTestingServices = true
                        async let ef = net.checkAllEdgeFunctionsHealth()
                        async let bh = net.checkBackendHealth()
                        async let snap = net.fetchProjectSnapshot()
                        _ = await (ef, bh, snap)
                        isTestingServices = false
                        onToast("Diagnostica completata!")
                    }
                } label: {
                    HStack {
                        if isTestingServices {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "waveform.path.ecg")
                        }
                        Text("Testa Tutti i Servizi")
                    }
                }
                .disabled(isTestingServices)
            }

            // MARK: Database Storage Breakdown
            if let db = snapshot?.database {
                let usageColor: Color = db.usageFraction >= 1.0 ? .red : (db.usageFraction >= 0.85 ? .orange : .green)
                Section("Storage Database PostgreSQL") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Capacità Utilizzata")
                                .font(.system(size: 13, weight: .semibold))
                            Spacer()
                            Text("\(String(format: "%.2f", db.dbSizeMb)) / \(String(format: "%.0f", db.limitMb)) MB")
                                .font(.system(size: 12, weight: .bold, design: .monospaced))
                                .foregroundColor(usageColor)
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.black.opacity(0.08))
                                Capsule()
                                    .fill(usageColor)
                                    .frame(width: max(8, geo.size.width * min(1.0, db.usageFraction)))
                            }
                        }
                        .frame(height: 9)
                        Text(String(format: "%.1f%% della soglia Free/Base (500 MB)", db.usagePercent))
                            .font(.system(size: 10.5))
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 4)

                    ForEach(db.topTables) { tbl in
                        VStack(spacing: 4) {
                            HStack {
                                HStack(spacing: 6) {
                                    Text(tbl.isMaterializedView ? "MV" : "TBL")
                                        .font(.system(size: 8.5, weight: .black))
                                        .foregroundColor(tbl.isMaterializedView ? .purple : .indigo)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 2)
                                        .background((tbl.isMaterializedView ? Color.purple : Color.indigo).opacity(0.12))
                                        .cornerRadius(4)
                                    Text(tbl.tableName)
                                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                                        .lineLimit(1)
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: 1) {
                                    Text(String(format: "%.1f MB", tbl.sizeMb))
                                        .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                                    Text("~\(AdminFormatters.formatCompact(tbl.approxRows)) righe")
                                        .font(.system(size: 9))
                                        .foregroundColor(.secondary)
                                }
                            }
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.black.opacity(0.05))
                                    Capsule()
                                        .fill(tbl.isMaterializedView ? Color.purple : Color.indigo)
                                        .frame(width: max(3, geo.size.width * min(1.0, tbl.sizeMb / max(1.0, db.dbSizeMb))))
                                }
                            }
                            .frame(height: 4)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            // MARK: Admin Secret Key (PIPELINE_ADMIN_SECRET)
            Section {
                SecureField("PIPELINE_ADMIN_SECRET", text: $net.adminSecret)
                    .font(.system(size: 13, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)

                if let res = secretVerificationResult {
                    HStack(spacing: 6) {
                        Image(systemName: res.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundColor(res.ok ? .green : .red)
                        Text(res.message)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(res.ok ? .green : .red)
                    }
                }

                HStack {
                    Button {
                        Task {
                            isVerifyingSecret = true
                            let (feed, err) = await net.fetchModerationFeed(limit: 1)
                            if feed != nil {
                                secretVerificationResult = (true, "Chiave valida! Moderazione & azioni attive.")
                                await onRefreshAll()
                            } else {
                                secretVerificationResult = (false, err ?? "Chiave non valida.")
                            }
                            isVerifyingSecret = false
                        }
                    } label: {
                        HStack {
                            if isVerifyingSecret { ProgressView().controlSize(.small) }
                            Text("Verifica Chiave")
                        }
                    }
                    .disabled(!net.hasAdminSecret || isVerifyingSecret)

                    Spacer()

                    if net.hasAdminSecret {
                        Button("Rimuovi", role: .destructive) {
                            net.adminSecret = ""
                            secretVerificationResult = nil
                            onToast("Chiave rimossa dal dispositivo.")
                        }
                    }
                }
            } header: {
                Text("Chiave Admin Supabase")
            } footer: {
                Text("Abilita direttamente da iPhone: lettura feedback ricerca AI, segnalazioni negozi (`store_reports`), pulizia sessioni fallite e refresh cache negozi.")
            }

            // MARK: Backend Endpoint Configuration
            Section("Endpoint Backend FastAPI") {
                TextField("URL Backend", text: $net.backendURL)
                    .font(.system(size: 12.5, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)

                HStack(spacing: 10) {
                    Button("Render Prod") {
                        net.backendURL = AdminNetworkService.defaultProductionBackendURL
                        onToast("URL impostato su Render Prod")
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .buttonStyle(.bordered)

                    Button("Locale :8000") {
                        net.backendURL = AdminNetworkService.defaultLocalBackendURL
                        onToast("URL impostato su localhost:8000")
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .buttonStyle(.bordered)
                }

                Button("Test Ping Backend") {
                    Task {
                        let ok = await net.checkBackendHealth()
                        onToast(ok ? "Backend online!" : "Backend non raggiungibile / standby")
                    }
                }
            }

            // MARK: Maintenance
            Section("Manutenzione Catalogo") {
                Button {
                    Task {
                        isRunningMaintenance = true
                        do {
                            _ = try await net.refreshStoreHealthCacheDirect()
                            onToast("Cache salute negozi aggiornata!")
                            await onRefreshAll()
                        } catch {
                            onToast(error.localizedDescription)
                        }
                        isRunningMaintenance = false
                    }
                } label: {
                    Label("Aggiorna Cache Salute Negozi (Supabase)", systemImage: "arrow.triangle.2.circlepath.circle")
                }
                .disabled(isRunningMaintenance)

                Button {
                    Task {
                        isRunningMaintenance = true
                        do {
                            let ok = try await net.triggerRecluster()
                            onToast(ok ? "Re-clustering avviato in background!" : "Backend ha restituito errore.")
                        } catch {
                            onToast("Errore: \(error.localizedDescription)")
                        }
                        isRunningMaintenance = false
                    }
                } label: {
                    Label("Forza Re-clustering Entità (Backend)", systemImage: "square.stack.3d.up")
                }
                .disabled(!net.isBackendOnline || isRunningMaintenance)
            }
        }
    }

    private func statusPill(online: Bool, label: String, offlineColor: Color = .red) -> some View {
        let color = online ? Color.green : offlineColor
        return HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundColor(color)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(color.opacity(0.12))
        .clipShape(Capsule())
    }
}
