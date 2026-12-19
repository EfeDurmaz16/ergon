import ErgonAdd
import ErgonCatalog
import ErgonScan
import ErgonVerify
import Foundation

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.isEmpty || arguments.contains("--help") || arguments.contains("-h") {
    // `ergon <command> --help` is about that command only.
    print(arguments.first.flatMap(help(for:)) ?? usage)
    exit(arguments.isEmpty ? 64 : 0)
}
if arguments.first == "--version" { print("ergon \(ErgonScanner.version)"); exit(0) }
switch arguments[0] {
case "init": await runInit(Array(arguments.dropFirst()))
case "scan": runScan(Array(arguments.dropFirst()))
case "menus": runMenus(Array(arguments.dropFirst()))
case "add", "remove", "generate", "list": runProjectCommand(arguments[0], Array(arguments.dropFirst()))
case "build": runBuild(Array(arguments.dropFirst()))
case "verify": await runVerify(Array(arguments.dropFirst()))
case "call": await runCall(Array(arguments.dropFirst()))
case "catalog": await runCatalog(Array(arguments.dropFirst()))
case "doctor": runDoctor(Array(arguments.dropFirst()))
case "connect": runConnect(Array(arguments.dropFirst()))
case "completions": runCompletions(Array(arguments.dropFirst()))
case "version": runVersion(Array(arguments.dropFirst()))
case "bundle": runBundle(Array(arguments.dropFirst()))
case "ci": runCI(Array(arguments.dropFirst()))
case "upgrade": runUpgrade(Array(arguments.dropFirst()))
case "log": runLog(Array(arguments.dropFirst()))
case "describe": runDescribe(Array(arguments.dropFirst()))
case "facade": runFacade(Array(arguments.dropFirst()))
default: fail(usage, code: 64)
}
