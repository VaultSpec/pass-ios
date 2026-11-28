import Foundation
import VSPCLI

// vsp, embedded in VaultSpec Pass.app/Contents/MacOS. The commands live in PassCore's VSPCLI library.
let code = await VSPCommand(backend: SocketBackend()).main(Array(CommandLine.arguments.dropFirst()))
exit(code)
