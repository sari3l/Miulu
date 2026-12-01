import Foundation

extension SearchState {
    static func playlistContextID(for source: CatalogSource, accounts: MusicAccountStore) -> String {
        let accountID = accounts.account(for: source)?.userID ?? ""
        return "\(accountID.utf8.count):\(accountID):\(accounts.sessionVersion(for: source))"
    }
}
