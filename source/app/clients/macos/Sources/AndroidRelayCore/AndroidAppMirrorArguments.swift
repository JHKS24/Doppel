public enum AndroidAppMirrorArguments {
    public static func make(
        serial: String,
        application: AndroidApplication,
        options: ScrcpyOptions,
        activateApplication: Bool = true,
        wakeDevice: Bool? = nil
    ) -> [String] {
        var arguments = options.arguments(serial: serial)
        if activateApplication {
            arguments.append("--start-app=\(application.packageName)")
        }
        if !(wakeDevice ?? activateApplication) {
            arguments.append("--no-power-on")
        }
        return arguments
    }
}
