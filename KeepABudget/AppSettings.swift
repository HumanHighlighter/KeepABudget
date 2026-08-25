import Foundation

/// Simple app-wide settings backed by UserDefaults via @AppStorage.
struct AppSettingsKeys {
    static let defaultIncomeAmount = "AppSettings.defaultIncomeAmount"
    /// Percentage (0-100) of what's left after Required categories are fully
    /// topped up that goes straight to Net Savings before Optional
    /// categories get anything.
    static let savingsCutPercent = "AppSettings.savingsCutPercent"
}
