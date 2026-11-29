//
//  NativeSaveChangesAlert.swift
//  finpro
//
//  Reusable "Save Changes?" system alert with a native iOS blue primary "Save" button
//  (instead of the app's plum AccentColor) for leaving unsaved edits on fresh takes and drafts.
//  Save keeps the edits and leaves, Don't Save leaves without them, Cancel stays on the screen.
//

import SwiftUI
import UIKit

struct NativeSaveChangesAlert: ViewModifier {
    @Binding var isPresented: Bool
    let title: String
    let message: String
    let discardTitle: String
    let cancelTitle: String
    let saveTitle: String
    let onDiscard: () -> Void
    let onSave: () -> Void

    @State private var activeAlert: UIAlertController?

    func body(content: Content) -> some View {
        content
            .onChange(of: isPresented) { _, presented in
                if presented {
                    presentIfNeeded()
                } else if let alert = activeAlert {
                    activeAlert = nil
                    alert.dismiss(animated: true)
                }
            }
            .onDisappear {
                if let alert = activeAlert {
                    activeAlert = nil
                    alert.dismiss(animated: false)
                }
            }
    }

    private func presentIfNeeded() {
        guard activeAlert == nil else { return }
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow }
        var top = window?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        guard let presenter = top else {
            isPresented = false
            return
        }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.view.tintColor = .systemBlue
        let discard = UIAlertAction(title: discardTitle, style: .destructive) { _ in
            activeAlert = nil
            isPresented = false
            onDiscard()
        }
        // Cancel only closes the alert: the user stays on the screen with nothing lost.
        let cancel = UIAlertAction(title: cancelTitle, style: .cancel) { _ in
            activeAlert = nil
            isPresented = false
        }
        let save = UIAlertAction(title: saveTitle, style: .default) { _ in
            activeAlert = nil
            isPresented = false
            onSave()
        }
        alert.addAction(save)
        alert.addAction(discard)
        alert.addAction(cancel)
        alert.preferredAction = save
        activeAlert = alert
        presenter.present(alert, animated: true)
    }
}

extension View {
    /// Presents the reusable native iOS blue "Save Changes?" alert (Save, Don't Save, Cancel).
    func saveChangesAlert(
        isPresented: Binding<Bool>,
        title: String = "Save Changes?",
        message: String = "Your edits haven't been saved. Would you like to save them before leaving?",
        discardTitle: String = "Don't Save",
        cancelTitle: String = "Cancel",
        saveTitle: String = "Save",
        onDiscard: @escaping () -> Void,
        onSave: @escaping () -> Void
    ) -> some View {
        modifier(NativeSaveChangesAlert(
            isPresented: isPresented,
            title: title,
            message: message,
            discardTitle: discardTitle,
            cancelTitle: cancelTitle,
            saveTitle: saveTitle,
            onDiscard: onDiscard,
            onSave: onSave
        ))
    }
}
