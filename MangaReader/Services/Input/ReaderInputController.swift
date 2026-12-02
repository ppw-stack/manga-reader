import Foundation
import GameController

public enum ReaderInputAction: String, Codable, CaseIterable, Sendable {
    case nextPage
    case previousPage
    case toggleHUD
    case toggleAutoScroll

    public var displayName: String {
        switch self {
        case .nextPage: return "下一页"
        case .previousPage: return "上一页"
        case .toggleHUD: return "呼出 / 隐藏 HUD"
        case .toggleAutoScroll: return "开启 / 暂停自动滚动"
        }
    }
}

public enum ReaderInputTrigger: String, Codable, CaseIterable, Hashable, Sendable {
    case arrowLeft
    case arrowRight
    case space
    case tab
    case gamepadR1
    case gamepadL1
    case gamepadButtonB
    case gamepadButtonY

    public var displayLabel: String {
        switch self {
        case .arrowLeft: return "方向键左 ←"
        case .arrowRight: return "方向键右 →"
        case .space: return "空格键 Space"
        case .tab: return "Tab 键"
        case .gamepadR1: return "手柄 R1"
        case .gamepadL1: return "手柄 L1"
        case .gamepadButtonB: return "手柄 B 键"
        case .gamepadButtonY: return "手柄 Y 键"
        }
    }
}

/// 蓝牙手柄与外接键盘映射管理器（严格遵守 Guideline 2.5.9，不劫持系统音量键，SPEC §1 & §5.2）
public final class ReaderInputController: @unchecked Sendable {
    public var bindings: [ReaderInputTrigger: ReaderInputAction]
    public var onAction: (@Sendable (ReaderInputAction) -> Void)?

    public init(bindings: [ReaderInputTrigger: ReaderInputAction] = ReaderInputController.defaultBindings(for: .rtl)) {
        self.bindings = bindings
    }

    public static func defaultBindings(for direction: ReadingDirection) -> [ReaderInputTrigger: ReaderInputAction] {
        let isRTL = (direction == .rtl)
        return [
            .arrowLeft: isRTL ? .nextPage : .previousPage,
            .arrowRight: isRTL ? .previousPage : .nextPage,
            .space: .nextPage,
            .tab: .toggleHUD,
            .gamepadR1: .nextPage,
            .gamepadL1: .previousPage,
            .gamepadButtonB: .toggleHUD,
            .gamepadButtonY: .toggleAutoScroll
        ]
    }

    public func resolveAction(for trigger: ReaderInputTrigger) -> ReaderInputAction? {
        bindings[trigger]
    }

    public func bind(_ trigger: ReaderInputTrigger, to action: ReaderInputAction) {
        bindings[trigger] = action
    }

    public func startListening() {
        for controller in GCController.controllers() {
            attach(controller: controller)
        }
        NotificationCenter.default.addObserver(
            forName: .GCControllerDidConnect,
            object: nil,
            queue: .main
        ) { [weak self] note in
            if let controller = note.object as? GCController {
                self?.attach(controller: controller)
            }
        }
    }

    private func attach(controller: GCController) {
        guard let gamepad = controller.extendedGamepad else { return }
        gamepad.rightShoulder.pressedChangedHandler = { [weak self] _, _, pressed in
            guard pressed, let action = self?.resolveAction(for: .gamepadR1) else { return }
            self?.onAction?(action)
        }
        gamepad.leftShoulder.pressedChangedHandler = { [weak self] _, _, pressed in
            guard pressed, let action = self?.resolveAction(for: .gamepadL1) else { return }
            self?.onAction?(action)
        }
        gamepad.buttonB.pressedChangedHandler = { [weak self] _, _, pressed in
            guard pressed, let action = self?.resolveAction(for: .gamepadButtonB) else { return }
            self?.onAction?(action)
        }
        gamepad.buttonY.pressedChangedHandler = { [weak self] _, _, pressed in
            guard pressed, let action = self?.resolveAction(for: .gamepadButtonY) else { return }
            self?.onAction?(action)
        }
    }
}
