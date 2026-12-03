import Foundation

/// A request from another pane to show something in the Anatomy.
///
/// This is what makes the anatomy the centre of the app rather than a seventh tab. The
/// entitlements pane knows an application group by its identifier, the privacy pane knows a
/// manifest by its component, the uninstall pane knows a file by its path and the process list
/// knows a process by its identifier — none of them knows or should know an anatomy entity id.
/// So the request names the thing the way the pane that made it knows it, and resolving it
/// against the graph is the graph's job.
///
/// A request that resolves to nothing is dropped rather than reported. The anatomy may not have
/// finished assembling, and an alert saying "that is not in the graph yet" would be a worse
/// answer than the pane simply opening on what it has.
struct AnatomyFocusRequest: Equatable, Sendable {
    /// How the asking pane knows the thing.
    enum Subject: Equatable, Sendable {
        /// A bundle-relative component id, which is how the bundle, contents and process panes
        /// address components.
        case component(String)
        /// A path on disk, which is how the uninstall pane addresses a related file.
        case path(String)
        /// An identifier that *is* the thing: a group name, a team, an entitlement key.
        case identifier(String, AnatomyEntityType)
        case process(Int32)
        case entity(AnatomyEntity.ID)
    }

    /// How the reader should be shown the answer.
    ///
    /// Lives here rather than on the view so the request is a domain object and can be resolved
    /// — and tested — without a window. Path normalisation is the thing worth testing: a pane
    /// that hands over `/Users/…/Library/Preferences/x.plist` has to reach the entity the
    /// uninstall analyzer recorded, and the two only meet if both are canonicalised the same
    /// way. That is a one-line mistake to make and an invisible one to carry.
    enum Mode: String, Sendable, CaseIterable {
        case tree = "Tree", graph = "Graph", structure = "Structure"
    }

    let subject: Subject
    /// How far around the focused thing to show. Two hops is enough to see what something is
    /// part of and what it is made of without opening the whole graph.
    var depth = 2
    /// Panes that ask "show me the members of this group" want the picture; panes that ask
    /// "where does this file come from" want the outline and its chain.
    var preferredMode: Mode = .tree

    func resolve(in anatomy: ApplicationAnatomy) -> AnatomyEntity? {
        switch subject {
        case let .entity(id):
            return anatomy.entity(id)
        case let .component(componentID):
            return anatomy.entity(forComponent: componentID)
        case let .path(path):
            let canonical = URL(fileURLWithPath: path).canonicalPath
            return anatomy.entities.first { $0.identity.canonicalPath == canonical }
        case let .identifier(identifier, type):
            return anatomy.entities.first { $0.type == type && $0.identity.identifier == identifier }
                ?? anatomy.entities.first { $0.identity.identifier == identifier }
        case let .process(pid):
            return anatomy.entities.first { $0.identity.processIdentity?.pid == pid }
        }
    }

    /// Shows a bundle component in the outline, with what it is part of and what it holds.
    static func component(_ id: String) -> AnatomyFocusRequest {
        AnatomyFocusRequest(subject: .component(id))
    }

    /// Shows everything that names a shared identifier — a group, a team, an entitlement.
    ///
    /// Drawn rather than outlined: "who else is in this group" is a question about a shape, and
    /// a picture of three components around one group answers it in one glance.
    static func members(of identifier: String, type: AnatomyEntityType) -> AnatomyFocusRequest {
        AnatomyFocusRequest(subject: .identifier(identifier, type), depth: 1, preferredMode: .graph)
    }

    /// Shows how a file on disk is connected to the application, and how strongly.
    static func file(at path: String) -> AnatomyFocusRequest {
        AnatomyFocusRequest(subject: .path(path), depth: 2)
    }

    static func process(_ pid: Int32) -> AnatomyFocusRequest {
        AnatomyFocusRequest(subject: .process(pid), depth: 3)
    }
}
