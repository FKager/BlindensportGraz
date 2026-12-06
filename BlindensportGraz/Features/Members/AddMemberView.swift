import SwiftUI
import SwiftData

/// New roster entry. Only first and last name are required; the Grazer VSC
/// fields (number, Sport-ID, Beitrittserklärung, Behinderungsklasse, …) only
/// appear once "Mitglied des Grazer VSC" is switched on (user request
/// 2026-12-06).
struct AddMemberView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    /// Not inserted until Speichern, so Abbrechen leaves nothing behind.
    @State private var draft = Member(firstName: "", lastName: "", memberOfGVSC: false)

    /// What's missing before saving; shown above the buttons and read out.
    @State private var formMessage: String?

    /// What's missing before saving, in German; nil if nothing.
    static func missingInput(firstName: String, lastName: String) -> String? {
        if firstName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || lastName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return String(localized: "Bitte gib Vor- und Nachnamen ein.")
        }
        return nil
    }

    var body: some View {
        NavigationStack {
            Form {
                FormTitleHeader(title: "Neues Mitglied")
                Section {
                    StackedField(label: "Vorname", text: $draft.firstName)
                    StackedField(label: "Nachname", text: $draft.lastName)
                    StackedField(label: "Titel", text: $draft.title)
                    Picker("Geschlecht", selection: $draft.gender) {
                        Text("–").tag("")
                        Text("weiblich").tag("f")
                        Text("männlich").tag("m")
                    }
                    OptionalDatePicker(label: "Geburtsdatum", date: $draft.birthDate)
                } header: {
                    SectionHeading("Mitglied")
                } footer: {
                    Text("Nur Vor- und Nachname sind Pflichtfelder.")
                        .foregroundStyle(Theme.Palette.secondary)
                }
                Section(heading: "Adresse") {
                    StackedField(label: "Straße", text: $draft.street)
                    StackedField(label: "PLZ", text: $draft.zip)
                        .keyboardType(.numberPad)
                    StackedField(label: "Ort", text: $draft.city)
                    StackedField(label: "Land", text: $draft.country)
                }
                Section(heading: "Kontakt") {
                    StackedField(label: "E-Mail", text: $draft.email)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    StackedField(label: "Telefon", text: $draft.phone)
                        .keyboardType(.phonePad)
                }
                Section(heading: "Abrechnung") {
                    StackedField(label: "Standardfunktion", text: $draft.defaultFunction)
                    StackedField(label: "SVNR", text: $draft.svnr)
                    if !Validation.isPlausibleAustrianSVNR(draft.svnr) {
                        Label("SVNR-Format ungewöhnlich", systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(Theme.Palette.warning)
                    }
                    StackedField(label: "IBAN", text: $draft.iban)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                    if !Validation.ibanChecksumIsValid(draft.iban) {
                        Label("IBAN-Prüfsumme ungültig", systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(Theme.Palette.warning)
                    }
                }
                Section(heading: "Mitgliedschaft") {
                    Toggle("Mitglied des Grazer VSC", isOn: $draft.memberOfGVSC)
                    if draft.memberOfGVSC {
                        StackedField(label: "Mitgliedsnummer", text: $draft.memberNumber)
                        DatePicker("Beigetreten", selection: $draft.joinedAt, displayedComponents: .date)
                        StackedField(label: "Sport-ID", text: $draft.sportId)
                        OptionalDatePicker(label: "Letzte sportärztl. Untersuchung", date: $draft.lastMedicalExamination)
                    }
                }
                if draft.memberOfGVSC {
                    GVSCApplicationFieldsSections(model: draft, includesPrivate: true)
                }
                Section(heading: "Notizen") {
                    StackedField(label: "Notizen", text: $draft.notes, axis: .vertical)
                        .lineLimit(3...6)
                }
                FormActionButtons(primaryTitle: "Speichern", cancelTitle: "Abbrechen", message: formMessage,
                                  onPrimary: attemptSave, onCancel: { dismiss() })
            }
        }
    }

    /// Speichern is never greyed out: it says what's missing instead.
    private func attemptSave() {
        if let missing = Self.missingInput(firstName: draft.firstName, lastName: draft.lastName) {
            formMessage = missing
            AccessibilityNotification.Announcement(missing).post()
            return
        }
        formMessage = nil
        draft.prepareNewEntry()
        modelContext.insert(draft)
        MemberService.save(draft, modelContext: modelContext)
        dismiss()
    }
}

extension Member {
    /// Before a new entry is saved: names trimmed, and for someone who isn't
    /// a Grazer VSC member the club fields are cleared, so nothing typed in
    /// and then hidden by switching the toggle off is stored.
    func prepareNewEntry() {
        firstName = firstName.trimmingCharacters(in: .whitespacesAndNewlines)
        lastName = lastName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !memberOfGVSC else { return }
        memberNumber = ""
        sportId = ""
        lastMedicalExamination = nil
        membershipType = ""
        citizenship = ""
        mobile = ""
        disabilityType = ""
        disabilityClass = ""
        disabilityCause = ""
        consentDataTransfer = nil
        consentPhotos = nil
        guardianFirstName = ""
        guardianLastName = ""
        guardianStreet = ""
        guardianZip = ""
        guardianCity = ""
        guardianPhone = ""
        guardianMobile = ""
        guardianEmail = ""
    }
}
