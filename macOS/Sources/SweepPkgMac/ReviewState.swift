import Foundation
import SweepPkgCore
import SweepPkgPresentation

struct ExampleReceipt: Sendable {
    let before: ReclaimCheckpointDocument
    let source: WorkspaceSource

    func verify() async throws -> VerificationProjection {
        guard let sample = source.example else { throw ExampleError.notEligible }
        let verifier = ReclaimVerifier(volumeCollector: source.volumes)
        let after = await verifier.checkpoint(paths: [sample.file.path], protect: [sample.protectedSource.path])
        return VerificationProjection(try await verifier.compare(before: before, after: after))
    }
}

extension WorkspaceData {
    /// A partial package graph is independent of the project. A partial disk or plan
    /// observation cannot proceed, even when it happens to list the expected path.
    func eligible(for preview: PlanProjection) -> Bool {
        guard let sample = source.example, let space, space.isComplete,
              preview.report.coverage == .complete, preview.report.document.observationID != nil,
              preview.choices.count == 1, let choice = preview.choices.first, choice.proposed.count == 1,
              let item = choice.proposed.first, item.path == sample.cache.path, item.grade == "safe",
              item.reasonCodes.isEmpty, let candidate = space.disk[item.resourceID],
              candidate.path == sample.cache.path, candidate.node.safety == .safe,
              candidate.children.count == 1, candidate.children.first?.path == sample.file.path,
              let estimate = choice.estimatedBytes, estimate > 0 else { return false }
        return true
    }
}

enum ReviewState {
    case preview(PlanProjection)
    case confirmation(PlanProjection)
    case executing
    case executed(ExampleReceipt)
    case measured(ExampleReceipt, VerificationProjection)
    case stopped(String)

    var canDismiss: Bool {
        if case .executing = self { return false }
        return true
    }
}

enum WorkspaceRead: Sendable {
    case loaded(WorkspaceData)
    case estimate(EstimateProjection)
    case preview(PlanProjection)
    case verified(ExampleReceipt, VerificationProjection, SpaceData?)
}
