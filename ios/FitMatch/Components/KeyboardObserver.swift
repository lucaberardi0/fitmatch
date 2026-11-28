import UIKit
import Combine
import SwiftUI

// MARK: - Production-Grade Keyboard Observer for SwiftUI

public final class KeyboardObserver: ObservableObject {
    public static let shared = KeyboardObserver()

    @Published public var keyboardHeight: CGFloat = 0
    @Published public var effectiveKeyboardOffset: CGFloat = 0
    @Published public var isKeyboardVisible: Bool = false
    private var cancellables = Set<AnyCancellable>()

    public var currentBottomSafeArea: CGFloat {
        let scenes = UIApplication.shared.connectedScenes
        let windowScene = scenes.first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene
            ?? scenes.first as? UIWindowScene
        let window = windowScene?.windows.first(where: { $0.isKeyWindow })
            ?? windowScene?.windows.first
        return window?.safeAreaInsets.bottom ?? 34
    }

    private init() {
        NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)
            .receive(on: DispatchQueue.main)
            .compactMap { notification -> (CGFloat, Double)? in
                guard let frame = (notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue else { return nil }
                let duration = (notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
                let screenHeight = UIScreen.main.bounds.height
                let height = max(0, screenHeight - frame.minY)
                return (height, max(0.18, duration))
            }
            .sink { [weak self] (height, duration) in
                guard let self = self else { return }
                let safeArea = self.currentBottomSafeArea
                let visible = height > 1.0
                let offset = visible ? max(0, height - safeArea) : 0
                if abs(self.effectiveKeyboardOffset - offset) < 0.5 && self.isKeyboardVisible == visible {
                    return
                }
                withAnimation(.spring(response: max(0.24, duration * 0.95), dampingFraction: 0.92)) {
                    self.keyboardHeight = visible ? height : 0
                    self.effectiveKeyboardOffset = offset
                    self.isKeyboardVisible = visible
                }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)
            .receive(on: DispatchQueue.main)
            .compactMap { notification -> Double in
                let duration = (notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
                return max(0.18, duration)
            }
            .sink { [weak self] duration in
                guard let self = self else { return }
                if !self.isKeyboardVisible && self.effectiveKeyboardOffset == 0 {
                    return
                }
                withAnimation(.spring(response: max(0.24, duration * 0.95), dampingFraction: 0.92)) {
                    self.keyboardHeight = 0
                    self.effectiveKeyboardOffset = 0
                    self.isKeyboardVisible = false
                }
            }
            .store(in: &cancellables)
    }
}
