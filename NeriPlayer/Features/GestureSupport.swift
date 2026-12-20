import SwiftUI

// MARK: - iOS 侧滑返回 / 弹窗右滑关闭
/// 给 sheet / 全屏弹层内容添加系统风格「左边缘右滑关闭」手势：
/// 仅当手指从屏幕左边缘（默认 44pt 内）开始、以水平向右滑动为主且位移足够时才触发，
/// 不会干扰列表滚动、横向封面滑动、Slider 拖动等手势。
struct SwipeBackToDismiss: ViewModifier {
    @Environment(\.dismiss) private var dismiss
    var edgeWidth: CGFloat = 44
    var threshold: CGFloat = 72

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .simultaneousGesture(
                DragGesture(minimumDistance: 18, coordinateSpace: .local)
                    .onEnded { value in
                        guard value.startLocation.x <= edgeWidth else { return }
                        guard value.translation.width >= threshold else { return }
                        guard abs(value.translation.height) <= abs(value.translation.width) * 1.4 else { return }
                        dismiss()
                    }
            )
    }
}

extension View {
    /// 左边缘右滑关闭（适配 iOS 返回手势）
    func swipeBackToDismiss(edgeWidth: CGFloat = 44, threshold: CGFloat = 72) -> some View {
        modifier(SwipeBackToDismiss(edgeWidth: edgeWidth, threshold: threshold))
    }
}
