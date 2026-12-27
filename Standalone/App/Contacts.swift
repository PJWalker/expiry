import Contacts
import MailCore

/// Names and addresses from the user's Contacts, for suggestions. Nothing leaves this Mac.
enum ContactAddresses {
    /// Asks for access the first time. The system remembers the answer.
    static func load() async -> [Address] {
        let status = CNContactStore.authorizationStatus(for: .contacts)
        guard status == .authorized || status == .notDetermined else { return [] }
        return await Task.detached(priority: .userInitiated) { () -> [Address] in
            let store = CNContactStore()
            guard (try? await store.requestAccess(for: .contacts)) == true else { return [] }
            let keys = [CNContactFormatter.descriptorForRequiredKeys(for: .fullName), CNContactOrganizationNameKey as CNKeyDescriptor, CNContactEmailAddressesKey as CNKeyDescriptor]
            var found: [Address] = []
            try? store.enumerateContacts(with: CNContactFetchRequest(keysToFetch: keys)) { c, _ in
                let name = CNContactFormatter.string(from: c, style: .fullName) ?? c.organizationName
                found += c.emailAddresses.map { Address(name: name, email: $0.value as String) }
            }
            return found
        }.value
    }
}
