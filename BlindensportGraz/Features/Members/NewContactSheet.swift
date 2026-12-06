import Contacts
import ContactsUI
import SwiftUI

/// Apple's "Neuer Kontakt" screen, filled in with `contact`: the user checks
/// it and saves it to the iPhone's contacts, or cancels. The system screen
/// does the saving, so the app needs no access to the contacts.
struct NewContactSheet: UIViewControllerRepresentable {
    let contact: CNMutableContact
    let onFinish: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onFinish: onFinish)
    }

    func makeUIViewController(context: Context) -> UINavigationController {
        let editor = CNContactViewController(forNewContact: contact)
        editor.contactStore = CNContactStore()
        editor.delegate = context.coordinator
        return UINavigationController(rootViewController: editor)
    }

    func updateUIViewController(_ controller: UINavigationController, context: Context) {}

    final class Coordinator: NSObject, CNContactViewControllerDelegate {
        let onFinish: () -> Void

        init(onFinish: @escaping () -> Void) {
            self.onFinish = onFinish
        }

        func contactViewController(_ viewController: CNContactViewController, didCompleteWith contact: CNContact?) {
            onFinish()
        }
    }
}
