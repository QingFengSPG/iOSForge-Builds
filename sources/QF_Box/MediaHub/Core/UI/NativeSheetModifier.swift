import SwiftUI
import UIKit

/// iOS 15+ 原生半屏抽屉封装（支持 .medium() / .large() 阻尼拖拽）
struct NativeSheetModifier<SheetContent: View>: ViewModifier {
    @Binding var isPresented: Bool
    let detents: [UISheetPresentationController.Detent]
    let sheetContent: () -> SheetContent

    func body(content: Content) -> some View {
        content.background(
            NativeSheetPresenter(
                isPresented: $isPresented,
                detents: detents,
                sheetContent: sheetContent
            )
        )
    }
}

extension View {
    func nativeHalfSheet<SheetContent: View>(
        isPresented: Binding<Bool>,
        detents: [UISheetPresentationController.Detent] = [.medium(), .large()],
        @ViewBuilder content: @escaping () -> SheetContent
    ) -> some View {
        modifier(NativeSheetModifier(isPresented: isPresented, detents: detents, sheetContent: content))
    }
}

private struct NativeSheetPresenter<SheetContent: View>: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    let detents: [UISheetPresentationController.Detent]
    let sheetContent: () -> SheetContent

    func makeCoordinator() -> Coordinator {
        Coordinator(isPresented: $isPresented)
    }

    func makeUIViewController(context: Context) -> UIViewController {
        UIViewController()
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
        if isPresented {
            if let existing = context.coordinator.presentedHostingController {
                existing.rootView = sheetContent()
                return
            }

            let hosting = UIHostingController(rootView: sheetContent())
            hosting.modalPresentationStyle = .pageSheet
            if let sheet = hosting.sheetPresentationController {
                sheet.detents = detents
                sheet.prefersGrabberVisible = true
                sheet.prefersScrollingExpandsWhenScrolledToEdge = true
                sheet.delegate = context.coordinator
            }
            context.coordinator.presentedHostingController = hosting
            uiViewController.present(hosting, animated: true)
        } else if let existing = context.coordinator.presentedHostingController {
            existing.dismiss(animated: true) {
                context.coordinator.presentedHostingController = nil
            }
        }
    }

    final class Coordinator: NSObject, UISheetPresentationControllerDelegate {
        @Binding var isPresented: Bool
        weak var presentedHostingController: UIHostingController<SheetContent>?

        init(isPresented: Binding<Bool>) {
            _isPresented = isPresented
        }

        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            presentedHostingController = nil
            if isPresented {
                isPresented = false
            }
        }
    }
}
