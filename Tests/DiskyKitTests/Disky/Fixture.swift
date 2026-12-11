import Foundation

/// Output recorded from the real disky 0.11.0 (scan of a generated tree under a scratch HOME);
/// absolute scratch paths are replaced by `__ROOT__` (scanned tree) and `__DB__`.
enum DiskyFixture {
    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: Bundle.module.resourceURL!.appending(path: "Fixtures/disky/\(name)"))
    }

    static func text(_ name: String) throws -> String {
        String(decoding: try data(name), as: UTF8.self)
    }
}
