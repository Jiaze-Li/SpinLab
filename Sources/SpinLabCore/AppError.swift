import Foundation

package enum AppError: LocalizedError, Equatable {
    case validation(String)
    case notFound(String)
    case io(String)
    case sync(String)
    case state(String)
    case unknown(String)

    package var errorDescription: String? {
        switch self {
        case let .validation(message),
             let .notFound(message),
             let .io(message),
             let .sync(message),
             let .state(message),
             let .unknown(message):
            return message
        }
    }

    package static func from(_ error: Error, fallback: String) -> AppError {
        if let appError = error as? AppError {
            return appError
        }
        let message = (error as NSError).localizedDescription
        if message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .unknown(fallback)
        }
        return .unknown(message)
    }
}

package struct AppAlertState: Identifiable, Equatable {
    package let id: UUID = UUID()
    package let title: String
    package let message: String

    package init(
        title: String,
        message: String
    ) {
        self.title = title
        self.message = message
    }
}
