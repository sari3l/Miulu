import SwiftUI

enum MiuluGlassShape {
    case capsule
    case circle
    case rounded(CGFloat)
}

extension View {
    @ViewBuilder
    func miuluGlass(_ shape: MiuluGlassShape = .capsule) -> some View {
        switch shape {
        case .capsule:
            glassEffect(.regular.interactive(), in: .capsule)
        case .circle:
            glassEffect(.regular.interactive(), in: .circle)
        case .rounded(let radius):
            glassEffect(.regular.interactive(), in: .rect(cornerRadius: radius))
        }
    }
}

extension EnvironmentValues {
    @Entry var skeletonShimmerPosition: CGFloat? = nil
}

