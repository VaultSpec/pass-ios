#if os(macOS)
import Foundation
import VSPCLI

// vsp: VaultSpec Pass on the command line. Everything goes through the Mac app's control socket.
let code = await VSPCommand(backend: SocketBackend()).main(Array(CommandLine.arguments.dropFirst()))
exit(code)
#else
print("vsp needs macOS.")
#endif
