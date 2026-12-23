import Foundation

/// One owner shared by every main inspection window of the application.
/// Merely constructing this owner performs no reads or writes. Only a
/// terms-permitted window can lease the same bounded periodic worker.
/// Closing the last window cancels and drains its exact run before a
/// later window can resume checks. No background agent or launch at login.
actor UpdateMonitorLifecycle {
    typealias Entry = UpdateMonitorEnrollment.Entry
    enum EnrollmentResult: Equatable, Sendable {
        case enrolled, alreadyEnrolled, conflictingPath, notApproved, approvalFailed, capacity, unavailable
    }
    struct Display: Sendable {
        let entry: Entry?
        let attempt: UpdateMonitorEnrollment.ScheduleAttempt?
        let snapshots: [UpdateMonitorEvidence]
        let lastCheck: UpdateMonitorHistory.Attempt?
        let selectionMatches: Bool
        let available: Bool
        let historyAvailable: Bool
        let windowActive: Bool
        var change: UpdateMonitorEvidence.Change? {
            guard snapshots.count >= 2 else { return nil }
            return UpdateMonitorEvidence.compare(snapshots[snapshots.count-2], snapshots[snapshots.count-1])
        }
    }
    private let registry: UpdateMonitorEnrollmentStore
    private let history: UpdateMonitorHistoryStore
    private let verifier: @Sendable (URL) -> UpdateMonitorCapture.Verification
    private var generation = UUID()
    private var changingEnrollment = false
    private let coordinator: UpdateMonitorCoordinator
    private let interval: Duration
    private let now: @Sendable () -> Date
    private var windows: Set<UUID> = []
    private var loop: Task<Void, Never>?

    init(registry: UpdateMonitorEnrollmentStore, history: UpdateMonitorHistoryStore,
         interval: Duration = .seconds(60), now: @escaping @Sendable () -> Date = { Date() },
         verify: @escaping @Sendable (URL) -> UpdateMonitorCapture.Verification = UpdateMonitorCapture.verifyOffline) {
        self.registry = registry; self.history = history; self.verifier = verify
        coordinator = .init(registry: registry, history: history, verify: verify)
        self.interval = interval > .zero ? interval : .seconds(60)
        self.now = now
    }

    /// The stores are exactly the production history and separate opt-in
    /// registry. No directory is created unless an explicit consent is saved.
    nonisolated static func local() -> UpdateMonitorLifecycle? {
        guard let parent = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return nil }
        return .init(registry: .init(directory: parent.appendingPathComponent(
            "com.laszlo-farkas.appanatomy.update-monitor-enrollment", isDirectory: true)),
            history: .init(directory: parent.appendingPathComponent(
            "com.laszlo-farkas.appanatomy.update-monitor", isDirectory: true)))
    }

    var windowCount: Int { windows.count }

    func openWindow(acceptedRevision: Int) -> UUID? {
        guard TermsAcceptance.permitsUse(acceptedRevision: acceptedRevision), !Task.isCancelled else { return nil }
        let id = UUID()
        let first = windows.isEmpty
        windows.insert(id)
        if first {
            generation = UUID()
            // The previous loop is retained even after cancellation. A
            // fast reopening cannot race a previous worker's commit.
            let previous = loop, coordinator = self.coordinator
            let interval = self.interval, now = self.now
            loop = Task.detached(priority: .utility) {
                await previous?.value
                while !Task.isCancelled {
                    _ = await coordinator.tick(at: now())
                    do { try await Task.sleep(for: interval) }
                    catch { return }
                }
            }
        }
        return id
    }

    func closeWindow(_ id: UUID) async {
        guard windows.remove(id) != nil, windows.isEmpty else { return }
        generation = UUID()
        let old = loop
        old?.cancel()
        await old?.value
        // Do not nil loop here: a new lease can have arrived while draining.
    }

    /// Read only the chosen exact path, never list other enrollments in
    /// the selected-app panel. A changed identity can still stop the old
    /// exact path's enrollment, but must not display its historical facts.
    func display(_ selection: UpdateMonitorSession.Selection) -> Display {
        do {
            let state=try registry.load()
            let entry=state.entries.first{$0.path==selection.subject.url.path}
            let match=entry.map{$0.scope==selection.scope} ?? (selection.scope != nil)
            let saved=try? history.load()
            let scope=match ? selection.scope : nil
            return .init(entry:entry,attempt:entry.flatMap{state.attempt(for:$0)},
                         snapshots:scope.flatMap{saved?.snapshots(for:$0)} ?? [],
                         lastCheck:scope.flatMap{saved?.latestAttempt(for:$0)},
                         selectionMatches:match,available:true,historyAvailable:saved != nil,windowActive:!windows.isEmpty)
        } catch {
            return .init(entry:nil,attempt:nil,snapshots:[],lastCheck:nil,
                         selectionMatches:false,available:false,historyAvailable:false,windowActive:!windows.isEmpty)
        }
    }

    /// The caller presents a separate persistent consent for the exact
    /// selected path and current signature, not just a click on Inspect.
    /// No work or durable write if the active view's approval or the
    /// lifecycle generation is lost before the reviewed commit.
    func enroll(_ selection: UpdateMonitorSession.Selection, explicitlyApproved: Bool,
                stillApproved: @escaping @Sendable () -> Bool) async -> EnrollmentResult {
        guard explicitlyApproved,stillApproved(),!Task.isCancelled,!windows.isEmpty,!changingEnrollment,
              let scope=selection.scope else{return .notApproved}
        guard (try? history.load()) != nil else{return .unavailable}
        let current=generation,verify=verifier
        changingEnrollment=true
        defer{changingEnrollment=false}
        let worker=Task.detached(priority:.utility) {
            guard stillApproved(),!Task.isCancelled else{return nil as UpdateMonitorCapture.Approval?}
            return UpdateMonitorCapture.approve(subject:selection.subject,
                reviewedVersion:selection.version,reviewedBuild:selection.build,
                reviewedSignature:selection.signature,explicitlyApproved:true,verify:verify)
        }
        let approval=await withTaskCancellationHandler{await worker.value} onCancel:{worker.cancel()}
        guard current==generation,!windows.isEmpty,stillApproved(),!Task.isCancelled else{return .notApproved}
        guard let approval,approval.scope==scope else{return .approvalFailed}
        do {
            // Actor isolation serializes this commit with last-window close;
            // the independent presentation gate is checked through fsync.
            switch try registry.enroll(approval,explicitlyApproved:true,at:now(),stillApproved:stillApproved) {
            case .enrolled:return .enrolled
            case .alreadyEnrolled:return .alreadyEnrolled
            case .conflictingPath:return .conflictingPath
            case .notApproved:return .notApproved
            case .capacity:return .capacity
            case .invalid:return .approvalFailed
            }
        } catch {return .unavailable}
    }

    /// Revoke the exact generation shown by the selected-path review.
    /// Coordinator drains its matching worker before removing consent.
    /// A changed signer may disable the old entry but may not read it.
    func disable(_ entry: Entry, selection: UpdateMonitorSession.Selection,
                 clearHistory: Bool, explicitlyApproved: Bool) async throws -> Bool {
        guard explicitlyApproved,!windows.isEmpty,!changingEnrollment,entry.path==selection.subject.url.path,
              !clearHistory || entry.scope==selection.scope else{return false}
        changingEnrollment=true
        defer{changingEnrollment=false}
        return try await coordinator.revoke(entry,clearHistory:clearHistory,explicitlyApproved:true)
    }

    // Clear inactive history only when no enrollment at that path exists.
    // The actor cannot interleave enrollment persistence during this write.
    func clearInactive(_ selection: UpdateMonitorSession.Selection, explicitlyApproved: Bool) throws -> Bool {
        guard explicitlyApproved,!windows.isEmpty,!changingEnrollment,let scope=selection.scope,
              try registry.load().entries.allSatisfy({$0.path != selection.subject.url.path}) else{return false}
        try history.forget(scope,explicitlyApproved:true)
        return true
    }

    /// Entry used by SwiftUI's cancellation-bound task; no window task
    /// can directly start a scan or keep a worker alive after it closes.
    func runWindow(acceptedRevision: Int) async {
        guard let lease = openWindow(acceptedRevision: acceptedRevision) else { return }
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(3600)) }
            catch { break }
        }
        await closeWindow(lease)
    }
}
