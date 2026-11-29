// Change notification for the A2UI state models, in plain Swift.
//
// The blueprint asks for event streams and stateful streams with a way to
// unsubscribe. Neither Combine nor Observation is available to a
// Foundation-only target built on Linux, so the models notify through these:
// a listener list and a handle that removes its listener. They are not
// thread-safe, on purpose. A model and everything subscribed to it belong to
// one isolation domain — in the app, the main actor — and an `@Observable`
// wrapper there adapts them to SwiftUI.

import Foundation

/// A handle that stops a listener. Unsubscribing twice is harmless.
public final class A2UISubscription {
    private var cancel: (() -> Void)?

    init(_ cancel: @escaping () -> Void) { self.cancel = cancel }

    public func unsubscribe() {
        let action = cancel
        cancel = nil
        action?()
    }

    public var isActive: Bool { cancel != nil }
}

/// A multicast event: every listener gets every value, in subscription order.
public final class A2UIEventSource<Value> {
    private var listeners: [(id: Int, handler: (Value) -> Void)] = []
    private var nextId = 0

    public init() {}

    @discardableResult
    public func subscribe(_ handler: @escaping (Value) -> Void) -> A2UISubscription {
        let id = nextId
        nextId += 1
        listeners.append((id, handler))
        return A2UISubscription { [weak self] in self?.listeners.removeAll { $0.id == id } }
    }

    func emit(_ value: Value) {
        // A listener that subscribes or unsubscribes while being told does not
        // change who hears this value.
        for listener in listeners { listener.handler(value) }
    }

    var hasListeners: Bool { !listeners.isEmpty }

    func removeAll() { listeners.removeAll() }
}
