import Foundation

extension DraftStore {
    /// Gives every draft without an account the one it belongs to: the account of its platform, else the first. Drafts that
    /// already have an account, or that no account fits yet, are left alone. Safe to run any number of times.
    public func assignAccounts(_ accounts: AccountStore) {
        guard !accounts.accounts().isEmpty, let all = try? list() else { return }
        for var d in all where d.accountID == nil {
            guard let owner = accounts.owner(of: d) else { continue }
            d.accountID = owner.id
            try? save(d)
        }
    }
}
