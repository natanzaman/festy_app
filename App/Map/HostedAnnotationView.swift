import SwiftUI
import MapKit

/// An annotation view whose picture is a SwiftUI view, so the markers keep their existing look.
final class HostedAnnotationView: MKAnnotationView {
    enum Anchor { case center, bottom }

    private var host: UIHostingController<AnyView>?

    func show<V: View>(_ content: V, anchor: Anchor) {
        if let host {
            host.rootView = AnyView(content)
        } else {
            let h = UIHostingController(rootView: AnyView(content))
            h.view.backgroundColor = .clear
            h.safeAreaRegions = []
            h.view.isUserInteractionEnabled = false      // taps belong to the annotation view, which MapKit selects
            addSubview(h.view)
            host = h
        }
        guard let host else { return }
        let size = host.sizeThatFits(in: CGSize(width: 240, height: 240))
        frame.size = size
        host.view.frame = CGRect(origin: .zero, size: size)
        centerOffset = anchor == .bottom ? CGPoint(x: 0, y: -size.height / 2) : .zero
    }
}
