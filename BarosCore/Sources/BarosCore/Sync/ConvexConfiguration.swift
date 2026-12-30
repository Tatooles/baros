import Foundation

public enum ConvexConfiguration {
    public static var deploymentURLString: String {
        AppEnvironmentConfiguration.current.convexDeploymentURL.absoluteString
    }
}
