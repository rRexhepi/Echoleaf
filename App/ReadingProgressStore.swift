import Foundation
import SwiftData
import InkAndEchoCore

extension ModelContext {
    /// Older builds could create duplicate progress rows when SwiftData
    /// deferred the inverse relationship update. Keep the newest position.
    @MainActor
    func consolidateReadingProgress(for book: Book) -> Bool {
        let bookID = book.id
        let descriptor = FetchDescriptor<ReadingProgress>(
            predicate: #Predicate<ReadingProgress> { $0.book?.id == bookID },
            sortBy: [SortDescriptor(\.lastReadAt, order: .reverse)]
        )
        guard let rows = try? fetch(descriptor), rows.count > 1, let latest = rows.first else {
            return false
        }
        book.progress = latest
        for extra in rows.dropFirst() {
            delete(extra)
        }
        return true
    }
}
