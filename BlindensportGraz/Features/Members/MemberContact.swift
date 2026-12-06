import Contacts

/// A roster entry as an iPhone contact (user request 2026-12-06): name,
/// title, address, e-mail, phone and mobile, and "Grazer VSC" as the
/// organisation for club members. Protected data (SVNR, IBAN, birth date,
/// disability) and the notes stay out: contacts are synced to iCloud.
enum MemberContact {
    static func contact(for member: Member) -> CNMutableContact {
        let contact = CNMutableContact()
        contact.givenName = trimmed(member.firstName)
        contact.familyName = trimmed(member.lastName)
        contact.namePrefix = trimmed(member.title)
        if member.memberOfGVSC {
            contact.organizationName = "Grazer VSC"
        }
        if !trimmed(member.email).isEmpty {
            contact.emailAddresses = [CNLabeledValue(label: CNLabelHome, value: trimmed(member.email) as NSString)]
        }
        var phones: [CNLabeledValue<CNPhoneNumber>] = []
        if !trimmed(member.phone).isEmpty {
            phones.append(CNLabeledValue(label: CNLabelPhoneNumberMain, value: CNPhoneNumber(stringValue: trimmed(member.phone))))
        }
        if !trimmed(member.mobile).isEmpty, trimmed(member.mobile) != trimmed(member.phone) {
            phones.append(CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: trimmed(member.mobile))))
        }
        contact.phoneNumbers = phones
        if !(member.street + member.zip + member.city + member.country).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let address = CNMutablePostalAddress()
            address.street = trimmed(member.street)
            address.postalCode = trimmed(member.zip)
            address.city = trimmed(member.city)
            address.country = trimmed(member.country)
            contact.postalAddresses = [CNLabeledValue(label: CNLabelHome, value: address)]
        }
        return contact
    }

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
