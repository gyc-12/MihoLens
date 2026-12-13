import Foundation

public enum ProxyHelperConstants {
    public static let machServiceName = "io.github.gyc-12.MihoLens.helper"
    public static let daemonPlistName = "io.github.gyc-12.MihoLens.helper.plist"
    public static let helperBundleProgram = "Contents/Library/HelperTools/io.github.gyc-12.MihoLens.helper"
    public static let helperBundlePlist = "Contents/Library/LaunchDaemons/io.github.gyc-12.MihoLens.helper.plist"
    public static let installedHelperPath = "/Library/PrivilegedHelperTools/io.github.gyc-12.MihoLens.helper"
    public static let installedPlistPath = "/Library/LaunchDaemons/io.github.gyc-12.MihoLens.helper.plist"
    public static let installedVersionPath = "/Library/PrivilegedHelperTools/io.github.gyc-12.MihoLens.helper.version"
    public static let helperVersion = 4
    public static let allowedClientBundleIdentifier = "io.github.gyc-12.MihoLens"
    public static let allowedClientRequirement = "identifier \"\(allowedClientBundleIdentifier)\""
}

@objc(ProxyHelperProtocol)
public protocol ProxyHelperProtocol {
    func ping(completion: @escaping (Bool, String?) -> Void)
    func setSystemProxy(
        host: String,
        httpPort: Int,
        httpsPort: Int,
        socksPort: Int,
        onlyIfDisabled: Bool,
        completion: @escaping (Bool, Bool, String?) -> Void)
    func clearSystemProxyIfMatching(
        host: String, httpPort: Int, httpsPort: Int, socksPort: Int,
        completion: @escaping (Bool, Bool, String?) -> Void)
    func getSystemProxyState(completion: @escaping (Bool, Bool, String?) -> Void)
    func getSystemProxyActiveTarget(completion: @escaping (Bool, String?, Int, String?) -> Void)
    func isSystemProxyConfigured(
        host: String,
        httpPort: Int,
        httpsPort: Int,
        socksPort: Int,
        completion: @escaping (Bool, Bool, String?) -> Void)
    func getSystemProxyExceptions(completion: @escaping (Bool, String?, String?) -> Void)
    func setSystemProxyExceptions(serializedExceptions: String, completion: @escaping (Bool, String?) -> Void)
}
